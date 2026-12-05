module db

import context
import strings
import time
import laravel.date

// Session is where a statement runs: the transaction the context is in, or
// a connection borrowed from the pool for one statement.
struct Session {
	dialect Dialect
	ctx     context.Context
mut:
	conn   Conn
	pool   &Pool        = unsafe { nil }
	tx     &Transaction = unsafe { nil }
	hold   &Hold        = unsafe { nil }
	broken bool
	// watching is the number the watcher knows the running statement by.
	watching u64
	// start is when the running statement began.
	start time.Time
}

// open_session readies the connection that runs a statement: the
// transaction's, or one from the pool of the writer or of a read replica.
fn open_session(ctx context.Context, stmt string) !Session {
	d := from(ctx)!
	name := connection_name(ctx, d)
	if tx := tx_from(ctx, name) {
		if tx.ended {
			return error(transaction_ended)
		}
		return Session{
			dialect: tx.core.pool.dialect
			ctx:     ctx
			conn:    tx.core.conn
			pool:    tx.core.pool
			tx:      tx
		}
	}
	mut configured := d.pool(name)!
	mut pool := configured.route(ctx, stmt)
	conn := pool.acquire()!
	return Session{
		dialect: pool.dialect
		ctx:     ctx
		conn:    conn
		pool:    pool
	}
}

// begin_statement makes the session ready to run one statement. In a
// transaction, statements take turns on its connection: the statement
// holds its transaction's level, as kind, until it is done.
fn (mut s Session) begin_statement(kind HoldKind) ! {
	if s.tx != unsafe { nil } {
		s.hold = s.tx.level.take(s.ctx, kind)!
		if s.tx.ended {
			s.hold.release()
			return error(transaction_ended)
		}
	}
	if err := canceled(s.ctx) {
		s.release()
		return err
	}
	if s.tx != unsafe { nil } {
		s.tx.core.mu.lock()
		if s.tx.core.guarded && s.tx.depth == 1 {
			s.tx.core.guard()
		}
	}
	s.watching = watch(s.ctx, s.conn)
	s.start = time.now()
}

// end_statement ends the statement's turn on the connection. A cursor
// keeps its transaction's level until it is closed.
fn (mut s Session) end_statement() {
	unwatch(s.watching)
	if s.tx != unsafe { nil } {
		s.tx.core.mu.unlock()
	}
}

// release lets go of the transaction's level.
fn (mut s Session) release() {
	if s.hold != unsafe { nil } {
		s.hold.release()
	}
}

// failed remembers a connection that broke, so the pool doesn't keep it,
// and returns the error to report: the context's cancellation, when it
// stopped the statement.
fn (mut s Session) failed(err IError, stmt string) IError {
	s.pool.finish(s.ctx, stmt, s.start, err)
	if err is DriverError {
		if err.failure == .lost_connection {
			s.broken = true
			if s.tx != unsafe { nil } {
				s.tx.core.broken = true
			}
		}
	}
	if stopped := canceled(s.ctx) {
		// An interrupted statement leaves a MySQL connection closed.
		if s.dialect in [.mysql, .mariadb] {
			s.broken = true
			if s.tx != unsafe { nil } {
				s.tx.core.broken = true
			}
		}
		return stopped
	}
	return wrap(err, stmt)
}

fn (mut s Session) query(stmt string, args []Value) !RowSet {
	s.begin_statement(.statement)!
	start := time.now()
	found := s.conn.query(stmt, args) or {
		s.end_statement()
		s.release()
		return s.failed(err, stmt)
	}
	s.end_statement()
	s.release()
	s.pool.listen(s.ctx, stmt, start)
	return found
}

fn (mut s Session) query_sets(stmt string, args []Value) ![]RowSet {
	s.begin_statement(.statement)!
	start := time.now()
	found := s.conn.query_sets(stmt, args) or {
		s.end_statement()
		s.release()
		return s.failed(err, stmt)
	}
	s.end_statement()
	s.release()
	s.pool.listen(s.ctx, stmt, start)
	return found
}

fn (mut s Session) exec(stmt string, args []Value) !Result {
	s.begin_statement(.statement)!
	start := time.now()
	result := s.conn.exec(stmt, args) or {
		s.end_statement()
		s.release()
		return s.failed(err, stmt)
	}
	s.end_statement()
	s.release()
	s.pool.listen(s.ctx, stmt, start)
	return result
}

fn (mut s Session) script(stmt string) ! {
	s.begin_statement(.statement)!
	start := time.now()
	s.conn.script(stmt) or {
		s.end_statement()
		s.release()
		return s.failed(err, stmt)
	}
	s.end_statement()
	s.release()
	s.pool.listen(s.ctx, stmt, start)
}

// stream runs a query and reads its rows as they come. It holds the
// session's connection, and a transaction's level as a cursor, until the
// rows are closed.
fn (mut s Session) stream(stmt string, args []Value) !&Stream {
	s.begin_statement(.cursor)!
	start := time.now()
	rows := s.conn.stream(stmt, args) or {
		s.end_statement()
		s.release()
		return s.failed(err, stmt)
	}
	// Other work of the transaction waits for the level, not for the lock.
	if s.tx != unsafe { nil } {
		s.tx.core.mu.unlock()
	}
	return &Stream{
		session: s
		rows:    rows
		stmt:    stmt
		start:   start
	}
}

// Stream is a query's rows as the database sends them, with the session
// they hold.
@[heap]
pub struct Stream {
mut:
	session Session
	rows    Rows
	stmt    string
	start   time.Time
	closed  bool
	failed  bool
	// statement is a prepared statement the rows came from, which closes
	// with them.
	statement ?Statement
	// quiet rows were read whole before the stream began, and reached
	// the listeners then.
	quiet bool
}

// columns returns the names of the columns of the rows.
pub fn (mut s Stream) columns() []string {
	return s.rows.columns()
}

// next reads the next row, which row returns, and reports whether there
// was one. A canceled context ends the rows with its error.
pub fn (mut s Stream) next() !bool {
	if s.closed {
		return false
	}
	if stopped := canceled(s.session.ctx) {
		s.failed = true
		s.close()
		return stopped
	}
	found := s.rows.next() or {
		s.failed = true
		failure := s.session.failed(err, s.stmt)
		s.close()
		return failure
	}
	if !found {
		s.close()
	}
	return found
}

// row returns the row that next read.
pub fn (s &Stream) row() Row {
	row := s.rows.row()
	return Row{
		columns: row.columns
		values:  row.values
		ctx:     s.session.ctx
	}
}

// close ends the rows and frees their connection. A query whose rows were
// all read without failing reaches the listeners.
pub fn (mut s Stream) close() {
	if s.closed {
		return
	}
	s.closed = true
	s.rows.close()
	if mut statement := s.statement {
		statement.close()
	}
	unwatch(s.session.watching)
	s.session.release()
	s.session.close()
	if !s.failed && !s.quiet {
		s.session.pool.listen(s.session.ctx, s.stmt, s.start)
	}
}

// stream runs a query and reads its rows one at a time, holding a
// connection until the last row is read or close is called:
//
//	mut rows := db.stream(r, 'select id, email from subscribers order by id')!
//	defer {
//		rows.close()
//	}
//	for rows.next()! {
//		send(rows.row())
//	}
pub fn stream(ctx context.Context, stmt string, args ...Value) !&Stream {
	return run_stream(ctx, stmt, args)
}

fn run_stream(ctx context.Context, stmt string, args []Value) !&Stream {
	mut s := open_session(ctx, stmt)!
	final, bound := ready(ctx, s, stmt, args) or {
		s.close()
		return err
	}
	return s.stream(final, bound) or {
		s.close()
		return err
	}
}

fn (mut s Session) close() {
	if s.tx != unsafe { nil } {
		return
	}
	if s.broken {
		s.pool.discard(mut s.conn)
	} else {
		s.pool.release(s.conn)
	}
}

// dialect_of returns the SQL dialect of the database a context's queries use.
pub fn dialect_of(ctx context.Context) !Dialect {
	d := from(ctx)!
	return d.dialect(connection_name(ctx, d))
}

// time_precision returns how many digits of a second the context's
// connection keeps in a time.
pub fn time_precision(ctx context.Context) !int {
	d := from(ctx)!
	return d.time_precision(connection_name(ctx, d))
}

// truncate cuts a time to a number of digits of a second, as a
// connection stores it.
pub fn truncate(t time.Time, digits int) time.Time {
	mut unit := 1_000_000_000
	for _ in 0 .. digits {
		unit /= 10
	}
	if digits >= 9 || t.nanosecond % unit == 0 {
		return t
	}
	return time.Time{
		...t
		nanosecond: t.nanosecond - t.nanosecond % unit
	}
}

// expand writes the expressions among a statement's values into it: a
// raw expression's SQL takes the place of its `?`, with the values of its
// own, and a list fills its `?` with one placeholder per item. Question
// marks inside quotes are left alone, and `??` stays a literal one.
fn expand(stmt string, args []Value) !(string, []Value) {
	if !stmt.contains('?') {
		if args.len > 0 {
			return error('db: ${args.len} values were bound, but the query has no ? placeholders')
		}
		return stmt, []Value{}
	}
	mut out := strings.new_builder(stmt.len + 16)
	mut bound := []Value{cap: args.len}
	mut next := 0
	mut quoted := u8(0)
	mut i := 0
	for i < stmt.len {
		c := stmt[i]
		if quoted != 0 {
			if c == quoted {
				quoted = 0
			}
			out.write_u8(c)
		} else if c == `'` || c == `"` || c == `\`` {
			quoted = c
			out.write_u8(c)
		} else if c == `?` && i + 1 < stmt.len && stmt[i + 1] == `?` {
			out.write_string('??')
			i++
		} else if c == `?` {
			if next >= args.len {
				return error('db: the query has more ? placeholders than the ${args.len} values bound')
			}
			arg := args[next]
			next++
			match arg {
				Raw {
					inner, inner_args := expand(arg.expr, arg.args)!
					out.write_string(inner)
					bound << inner_args
				}
				List {
					if arg.items.len == 0 {
						return error("db: an empty list can't fill a placeholder, because `in ()` isn't valid SQL: check for one before you run the query")
					}
					for n, item in arg.items {
						if n > 0 {
							out.write_string(', ')
						}
						bound << item
						out.write_u8(`?`)
					}
				}
				Query {
					return error("db: a subquery can't fill a ? of a statement written by hand: write its SQL with to_sql, or build the statement with db.table")
				}
				else {
					bound << arg
					out.write_u8(`?`)
				}
			}
		} else {
			out.write_u8(c)
		}
		i++
	}
	if next != args.len {
		return error('db: ${args.len} values were bound, but the query has only ${next} ? placeholders')
	}
	return out.str(), bound
}

// prepare makes a statement ready for a dialect: each `?` becomes `$1`,
// `$2`... on PostgreSQL, a list fills its `?` with one placeholder per
// item, a raw expression takes the place of its `?`, and `??` is a
// literal question mark. Question marks inside quotes are left alone. It
// returns the statement and the values to bind.
pub fn prepare(dialect Dialect, stmt string, args []Value) !(string, []Value) {
	flat, values := expand(stmt, args)!
	if !flat.contains('?') {
		return flat, values
	}
	mut out := strings.new_builder(flat.len + 16)
	mut bound := []Value{cap: values.len}
	mut quoted := u8(0)
	mut i := 0
	for i < flat.len {
		c := flat[i]
		if quoted != 0 {
			if c == quoted {
				quoted = 0
			}
			out.write_u8(c)
		} else if c == `'` || c == `"` || c == `\`` {
			quoted = c
			out.write_u8(c)
		} else if c == `?` && i + 1 < flat.len && flat[i + 1] == `?` {
			out.write_u8(`?`)
			i++
		} else if c == `?` {
			bound << normalize(values[bound.len])
			out.write_string(placeholder(dialect, bound.len))
		} else {
			out.write_u8(c)
		}
		i++
	}
	return out.str(), bound
}

// settle gives the values that are read when a statement runs: the
// application's time, for a query that compares with now or today.
fn settle(ctx context.Context, bound []Value, digits int, now fn () time.Time) ![]Value {
	if !bound.any(it is Clock || it is Excluded || it is time.Time || it is Sealed) {
		return bound
	}
	mut out := []Value{cap: bound.len}
	for value in bound {
		match value {
			Clock {
				at := truncate(now().local_to_utc(), digits)
				out << if value.today { Value(at.ymmdd()) } else { Value(at) }
			}
			Excluded {
				return error("db: db.excluded('${value.column}') names an upsert's incoming column, so it's only for upsert_set")
			}
			Sealed {
				encrypter := encrypter_of(ctx)!
				out << Value(value.seal(encrypter))
			}
			time.Time {
				// The connection stores a time as it is written, cut to
				// its precision: a database that rounded it could move a
				// time written now into the future.
				out << Value(truncate(value, digits))
			}
			else {
				out << value
			}
		}
	}
	return out
}

// ready prepares a statement and its values for a connection.
fn ready(ctx context.Context, s &Session, stmt string, args []Value) !(string, []Value) {
	final, bound := prepare(s.dialect, stmt, args)!
	return final, settle(ctx, bound, s.pool.digits, fn [ctx] () time.Time {
		return date.now(ctx)
	})!
}

fn placeholder(dialect Dialect, n int) string {
	return if dialect == .postgres { '$${n}' } else { '?' }
}

fn run_query(ctx context.Context, stmt string, args []Value) ![]Row {
	return run_set(ctx, stmt, args)!.rows
}

// stamp gives each row the context of the query that read it, whose
// encrypter decrypts its crypt.Encrypted columns.
fn stamp(set RowSet, ctx context.Context) RowSet {
	mut rows := []Row{cap: set.rows.len}
	for row in set.rows {
		rows << Row{
			columns: row.columns
			values:  row.values
			ctx:     ctx
		}
	}
	return RowSet{
		columns: set.columns
		rows:    rows
	}
}

// run_set runs a query and returns its rows with its columns' names, which
// say what the query read even when no row matched.
fn run_set(ctx context.Context, stmt string, args []Value) !RowSet {
	mut s := open_session(ctx, stmt)!
	defer {
		s.close()
	}
	final, bound := ready(ctx, s, stmt, args)!
	return stamp(s.query(final, bound)!, ctx)
}

fn run_exec(ctx context.Context, stmt string, args []Value) !Result {
	mut s := open_session(ctx, stmt)!
	defer {
		s.close()
	}
	final, bound := ready(ctx, s, stmt, args)!
	return s.exec(final, bound)
}

// ResultSets are the result sets of a statement that returns several:
// see select_sets.
pub struct ResultSets {
pub:
	sets []RowSet
}

// select_sets runs a statement that returns several result sets, such as
// a call of a MySQL or MariaDB procedure, and returns each of them:
//
//	sets := db.select_sets(r, 'call customer_summary(?)', id)!
//	users := sets.read[User](0)!
//	orders := sets.read[Order](1)!
//
// Several statements without values, separated by semicolons, return a
// set each. A statement that fails among them fails the call.
pub fn select_sets(ctx context.Context, stmt string, args ...Value) !ResultSets {
	mut s := open_session(ctx, stmt)!
	defer {
		s.close()
	}
	final, bound := ready(ctx, s, stmt, args)!
	return ResultSets{
		sets: s.query_sets(final, bound)!.map(stamp(it, ctx))
	}
}

// read returns the rows of the result set at index as Ts. A statement that
// returned fewer sets is an error.
pub fn (r ResultSets) read[T](index int) ![]T {
	if index < 0 || index >= r.sets.len {
		return error('db: the query returned ${r.sets.len} result sets, so it has no set ${index + 1} to read')
	}
	return read_set[T](r.sets[index], Source{})
}

// rows runs a query and returns its rows as they came, without mapping
// them to a type.
pub fn rows(ctx context.Context, stmt string, args ...Value) ![]Row {
	return run_query(ctx, stmt, args)
}

// select runs a query and returns every row as a T: a struct, filled by
// column names, or a plain value read from the first column.
//
//	users := db.select[User](r, 'select * from users where votes > ?', 100)!
//	emails := db.select[string](r, 'select email from users')!
pub fn select[T](ctx context.Context, stmt string, args ...Value) ![]T {
	found := run_query(ctx, stmt, args)!
	mut out := []T{cap: found.len}
	for row in found {
		out << read[T](row, Source{})!
	}
	return out
}

// select_one returns the first row. No row is a NotFoundError, which
// answers with a 404.
pub fn select_one[T](ctx context.Context, stmt string, args ...Value) !T {
	found := run_query(ctx, stmt, args)!
	if found.len == 0 {
		return NotFoundError{}
	}
	return read[T](found[0], Source{})!
}

// exec runs a statement that changes rows, or returns nothing.
pub fn exec(ctx context.Context, stmt string, args ...Value) !Result {
	return run_exec(ctx, stmt, args)
}

// unprepared runs several statements separated by semicolons, without
// binding values. Never put user input in it.
pub fn unprepared(ctx context.Context, stmt string) ! {
	// A script may write, so it runs on the writer.
	mut s := open_session(ctx, '')!
	defer {
		s.close()
	}
	s.script(stmt)!
}
