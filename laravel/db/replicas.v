module db

import context
import rand
import sync

// Sticky is where a request's or a command's reads go after it writes to
// a connection that has read replicas.
pub enum Sticky {
	// after_writes sends them to the writer for the rest of the request
	// or command, so code reads its own writes while the replicas catch up.
	after_writes
	// never keeps them on the replicas.
	never
}

// redact hides a URL's password.
fn redact(url string) string {
	at := url.last_index('@') or { return url }
	scheme := url.index('://') or { return url }
	if at < scheme {
		return url
	}
	credentials := url[scheme + 3..at]
	if credentials.contains(':') {
		return url[..scheme + 3] + credentials.all_before(':') + ':xxxxx' + url[at..]
	}
	return url
}

// port_of returns the port of a host such as replica-1:5432 or [::1]:5432,
// and '' when it names none.
fn port_of(host string) string {
	colon := host.index(':') or { return '' }
	if i := host.index(']:') {
		return host[i + 2..]
	}
	if host.contains(']') {
		return ''
	}
	return host[colon + 1..]
}

// host_of returns the host and port of a server's URL, and '' for a URL
// without one, such as SQLite's.
fn host_of(url string) string {
	if !url.contains('://') {
		return ''
	}
	authority := url.all_after('://').all_before('/').all_before('?')
	return authority.all_after_last('@')
}

// with_port gives a host the port of a URL when the host names none, so a
// replica listed as replica-1 shares the primary's port.
fn with_port(host string, url string) string {
	port := port_of(host_of(url))
	if port_of(host) != '' || port == '' {
		return host
	}
	bare := host.trim('[]')
	return if bare.contains(':') { '[${bare}]:${port}' } else { '${bare}:${port}' }
}

// reader_url returns the URL of a read replica: the entry itself when it
// is a URL, and otherwise the connection's URL with the entry as its host,
// so the replica keeps that URL's credentials, database and options, and
// its port unless the entry names one.
fn reader_url(entry string, url string) !string {
	if entry.contains('://') {
		return entry
	}
	if host_of(url) == '' {
		return error("db: the read host ${entry} needs a database server's URL to take the rest of its URL from, such as postgres://user@primary/app, but the URL is ${redact(url)}")
	}
	scheme := url.all_before('://')
	rest := url.all_after('://')
	authority := rest.all_before('/').all_before('?')
	after := rest[authority.len..]
	user := if authority.contains('@') { authority.all_before_last('@') + '@' } else { '' }
	return '${scheme}://${user}${with_port(entry, url)}${after}'
}

const writer_key = 'laravel.db.writer'
const writes_key = 'laravel.db.writes'

// Writes records the connections that a request or a command wrote to.
@[heap]
struct Writes {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	pools map[string]bool
	all   bool
}

// writer returns a context whose queries run on the connection's writer
// and not on its read replicas, for one query that must see what another
// request has just written, without sending the rest of the request's
// reads to the writer:
//
//	order := db.table('orders').find[Order](db.writer(r), id)!
pub fn writer(ctx context.Context) context.Context {
	return context.with_value(ctx, writer_key, context.Any(true))
}

fn on_writer(ctx context.Context) bool {
	if v := ctx.value(writer_key) {
		if v is bool {
			return v
		}
	}
	return false
}

// track_writes returns a context that records the connections written to
// through it, so the reads that follow a write on a sticky connection go
// to its writer. Requests, commands and jobs track their writes already:
// call it for a loop of your own that lives long, such as a consumer of
// messages, once for each message.
pub fn track_writes(ctx context.Context) context.Context {
	return context.with_value(ctx, writes_key, context.Any(&Writes{}))
}

fn writes_in(ctx context.Context) ?&Writes {
	v := ctx.value(writes_key) or { return none }
	if v is &Writes {
		return v
	}
	return none
}

// read_from_writer sends every read that follows to the writer, on every
// connection, for the rest of the request, command or job:
//
//	db.read_from_writer(r)
//
// Outside one, which tracks no writes, pass the context it returns to the
// queries that follow.
pub fn read_from_writer(ctx context.Context) context.Context {
	if mut w := writes_in(ctx) {
		w.mu.lock()
		w.all = true
		w.mu.unlock()
		return ctx
	}
	tracked := track_writes(ctx)
	if mut w := writes_in(tracked) {
		w.all = true
	}
	return tracked
}

const session_writes_key = 'laravel.db.session_writes'

// SessionWrites watches one request's writes to a connection for the
// session that sent it, as the Go port's scope.DatabaseWrites: the
// PreventStaleDatabaseReads middleware reads from the writer while a
// session's last write is recent, and remembers the write a request
// makes. A write in a transaction counts once the transaction commits.
@[heap]
pub struct SessionWrites {
pub:
	connection       string
	read_from_writer bool
mut:
	mu      &sync.Mutex = sync.new_mutex()
	written bool
}

// written reports whether the request wrote to the connection: an insert,
// update, delete, replace, merge or truncate that succeeded, committed.
pub fn (w &SessionWrites) written() bool {
	w.mu.lock()
	defer {
		w.mu.unlock()
	}
	return w.written
}

fn (w &SessionWrites) mark() {
	mut m := unsafe { w }
	m.mu.lock()
	m.written = true
	m.mu.unlock()
}

// watch_session_writes returns a context that records the writes to the
// connection, and sends its reads to the writer when read_from_writer is
// true.
pub fn watch_session_writes(ctx context.Context, connection string, read_from_writer bool) (context.Context, &SessionWrites) {
	writes := &SessionWrites{
		connection:       connection
		read_from_writer: read_from_writer
	}
	return context.with_value(ctx, session_writes_key, context.Any(writes)), writes
}

// session_writes_for returns the request's watcher when it watches the
// connection.
fn session_writes_for(ctx context.Context, connection string) ?&SessionWrites {
	v := ctx.value(session_writes_key) or { return none }
	if v is &SessionWrites {
		if v.connection == connection {
			return v
		}
	}
	return none
}

// record_write counts a statement that changed data for the session's
// later requests, apart from where this request reads: in a transaction,
// once it commits.
fn record_write(ctx context.Context, connection string, stmt string) {
	writes := session_writes_for(ctx, connection) or { return }
	if writes.written() {
		return
	}
	op, _ := statement_target(stmt)
	if op !in ['INSERT', 'UPDATE', 'DELETE', 'REPLACE', 'MERGE', 'TRUNCATE'] {
		return
	}
	if tx := tx_from(ctx, connection) {
		if tx.frame != unsafe { nil } {
			mut frame := tx.frame
			frame.note_writes(writes)
			return
		}
	}
	writes.mark()
}

// default_connection returns the name of the application's default
// connection, or none when the context has no database.
pub fn default_connection(ctx context.Context) ?string {
	d := from(ctx) or { return none }
	if d.default == '' {
		return none
	}
	return d.default
}

// route returns the pool that runs a statement: a read replica for a
// select outside a transaction, unless the context reads from the writer,
// and the writer otherwise. A statement that the writer runs counts as a
// write for a sticky connection.
fn (mut p Pool) route(ctx context.Context, stmt string) &Pool {
	if !is_select(stmt) {
		p.wrote(ctx)
		return p
	}
	if p.readers.len == 0 || on_writer(ctx) {
		return p
	}
	if session := session_writes_for(ctx, p.name) {
		if session.read_from_writer {
			return p
		}
	}
	if mut w := writes_in(ctx) {
		w.mu.lock()
		from_writer := w.all || (p.sticky && w.pools[p.name])
		w.mu.unlock()
		if from_writer {
			return p
		}
	}
	return p.readers[rand.intn(p.readers.len) or { 0 }]
}

// wrote records a write to a sticky connection in the context.
fn (p &Pool) wrote(ctx context.Context) {
	if !p.sticky {
		return
	}
	if mut w := writes_in(ctx) {
		w.mu.lock()
		w.pools[p.name] = true
		w.mu.unlock()
	}
}

// is_select reports whether a statement only reads, so a replica may run
// it. A statement that may write, such as insert ... returning, or a with
// clause, which may hold one on PostgreSQL, runs on the writer. So does a
// locking read, since a replica can't lock the writer's rows.
fn is_select(stmt string) bool {
	text := stmt.trim_left(' \t\r\n(')
	if text.len < 6 || text[..6].to_lower() != 'select' {
		return false
	}
	return !locks(text.to_lower())
}

// locks finds the lock clauses of PostgreSQL, MySQL and MariaDB: for
// update, for share, for no key update, for key share, and lock in share
// mode. One inside a string sends a read to the writer, which is safe.
fn locks(lower string) bool {
	words := sql_words(lower)
	for i, word in words {
		if word == 'for' && i + 1 < words.len {
			next := words[i + 1]
			if next in ['update', 'share'] {
				return true
			}
			if next == 'no' && i + 3 < words.len && words[i + 2] == 'key' && words[i + 3] == 'update' {
				return true
			}
			if next == 'key' && i + 2 < words.len && words[i + 2] == 'share' {
				return true
			}
		}
		if word == 'lock' && i + 3 < words.len && words[i + 1] == 'in' && words[i + 2] == 'share'
			&& words[i + 3] == 'mode' {
			return true
		}
	}
	return false
}

// sql_words splits a statement into its words and the marks between
// them: a mark other than space separates words that follow one another
// in the list but aren't side by side in the statement.
fn sql_words(text string) []string {
	mut words := []string{}
	mut word := []u8{}
	mut gap := false
	for c in text.bytes() {
		if c.is_letter() || c.is_digit() || c == `_` {
			if gap && word.len == 0 {
				words << ''
			}
			gap = false
			word << c
			continue
		}
		if word.len > 0 {
			words << word.bytestr()
			word = []u8{}
		}
		if !c.is_space() {
			gap = true
		}
	}
	if word.len > 0 {
		words << word.bytestr()
	}
	return words
}
