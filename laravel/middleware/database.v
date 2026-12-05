module middleware

import time
import laravel.date
import laravel.db
import laravel.log
import laravel.session
import laravel.web

// PreventStaleDatabaseReads reads from the default connection's writer
// while the session's last write to it is recent, so a person sees what
// they just saved even when the read replicas lag, as the Go port's. Add
// it after StartSession, for the routes that write and the ones that read:
//
//	m.web << middleware.PreventStaleDatabaseReads{}
//
// It counts inserts, updates, deletes, replaces, merges and truncates that
// succeed, and a write in a transaction once the transaction commits. The
// connection's sticky setting still decides the reads of the request that
// wrote.
pub struct PreventStaleDatabaseReads {
pub:
	// window is how long the session's requests read from the writer
	// after a request that wrote ends. Zero or less is two seconds.
	window time.Duration
}

// database_written_at is the session key of the time of the last write,
// kept as Go's JSON keeps a time.Time: RFC 3339 to the nanosecond. (A
// JSON number would lose the nanoseconds, read back as a float.)
const database_written_at = '_laravel_database_written_at'

pub fn (m PreventStaleDatabaseReads) handle(mut r web.Request, next web.Next) web.Response {
	connection := db.default_connection(r) or { return next(mut r) }
	window := if m.window <= 0 { 2 * time.second } else { m.window }
	mut s := r.session()
	now := date.now(r)
	mut recent := false
	if text := session.value[string](mut s, database_written_at) {
		if parsed := time.parse_rfc3339(text) {
			last := time.unix_nanosecond(parsed.unix(), parsed.nanosecond)
			recent = now.unix_nano() < last.unix_nano() + i64(window)
		}
	}
	ctx, writes := db.watch_session_writes(r.ctx, connection, recent)
	r.ctx = ctx
	res := next(mut r)
	if writes.written() {
		session.put(mut s, database_written_at, log.rfc3339_nano(date.now(r)))
	}
	return res
}
