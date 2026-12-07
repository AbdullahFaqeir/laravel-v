// Module sqlite is Laravel's SQLite driver. It talks to libsqlite3
// directly, so values keep their types: NULL, '' and 0 stay distinct, and
// blobs and numbers aren't turned into text.
//
// List it in your application's drivers, and point DATABASE_URL at a file:
//
//	DATABASE_URL=sqlite:storage/database.sqlite
module sqlite

import os
import sync
import time
import laravel.db

#flag -lsqlite3
#include "sqlite3.h"

@[typedef]
struct C.sqlite3 {}

@[typedef]
struct C.sqlite3_stmt {}

fn C.sqlite3_open(&char, &&C.sqlite3) int
fn C.sqlite3_close(&C.sqlite3) int
fn C.sqlite3_errmsg(&C.sqlite3) &char
fn C.sqlite3_extended_errcode(&C.sqlite3) int
fn C.sqlite3_extended_result_codes(&C.sqlite3, int) int
fn C.sqlite3_busy_timeout(&C.sqlite3, int) int
fn C.sqlite3_db_config(&C.sqlite3, int, ...voidptr) int
fn C.sqlite3_exec(&C.sqlite3, &char, voidptr, voidptr, &&char) int
fn C.sqlite3_free(voidptr)
fn C.sqlite3_prepare_v2(&C.sqlite3, &char, int, &&C.sqlite3_stmt, &&char) int
fn C.sqlite3_finalize(&C.sqlite3_stmt) int
fn C.sqlite3_reset(&C.sqlite3_stmt) int
fn C.sqlite3_clear_bindings(&C.sqlite3_stmt) int
fn C.sqlite3_interrupt(&C.sqlite3)
fn C.sqlite3_step(&C.sqlite3_stmt) int
fn C.sqlite3_bind_null(&C.sqlite3_stmt, int) int
fn C.sqlite3_bind_int64(&C.sqlite3_stmt, int, i64) int
fn C.sqlite3_bind_double(&C.sqlite3_stmt, int, f64) int
fn C.sqlite3_bind_text(&C.sqlite3_stmt, int, &char, int, voidptr) int
fn C.sqlite3_bind_blob(&C.sqlite3_stmt, int, voidptr, int, voidptr) int
fn C.sqlite3_column_count(&C.sqlite3_stmt) int
fn C.sqlite3_column_name(&C.sqlite3_stmt, int) &char
fn C.sqlite3_column_type(&C.sqlite3_stmt, int) int
fn C.sqlite3_column_int64(&C.sqlite3_stmt, int) i64
fn C.sqlite3_column_double(&C.sqlite3_stmt, int) f64
fn C.sqlite3_column_text(&C.sqlite3_stmt, int) &u8
fn C.sqlite3_column_blob(&C.sqlite3_stmt, int) voidptr
fn C.sqlite3_column_bytes(&C.sqlite3_stmt, int) int
fn C.sqlite3_changes(&C.sqlite3) int
fn C.sqlite3_last_insert_rowid(&C.sqlite3) i64

const sqlite_ok = 0
const sqlite_row = 100
const sqlite_done = 101
const sqlite_integer = 1
const sqlite_float = 2
const sqlite_text = 3
const sqlite_blob = 4
// SQLITE_DBCONFIG_DQS_DML and _DDL control whether a double-quoted name
// that matches no column is quietly read as a string.
const sqlite_dbconfig_dqs_dml = 1013
const sqlite_dbconfig_dqs_ddl = 1014
// SQLITE_TRANSIENT tells SQLite to copy a bound buffer.
const sqlite_transient = voidptr(-1)

// driver is the SQLite driver: `drivers: [sqlite.driver]`.
pub const driver = db.Driver{
	name:    'sqlite'
	schemes: ['sqlite']
	dialect: fn (_ string) db.Dialect {
		return .sqlite
	}
	open:    open
	single:  fn (options db.Options) bool {
		return is_memory(path_of(options))
	}
}

// path_of returns the database file a URL names: `sqlite:storage/app.sqlite`
// is relative to the application, `sqlite:///var/data/app.sqlite` is
// absolute, and `sqlite::memory:` is a database in memory.
fn path_of(options db.Options) string {
	mut path := options.url.all_after(':')
	if is_memory(path) {
		return ':memory:'
	}
	if path.starts_with('//') {
		path = path[2..]
	}
	path = path.all_before('?')
	if !os.is_abs_path(path) && options.base_path != '' {
		return os.join_path(options.base_path, path)
	}
	return path
}

fn is_memory(path string) bool {
	return path == ':memory:' || path == '' || path.starts_with(':memory:')
}

@[heap]
struct Conn {
mut:
	handle &C.sqlite3 = unsafe { nil }
	// live guards the handle against interrupt, which another thread
	// calls, while close frees it.
	live &sync.Mutex = sync.new_mutex()
	// opened is when the connection opened.
	opened time.Time = time.now()
}

fn open(options db.Options) !db.Conn {
	path := path_of(options)
	mut conn := &Conn{}
	if C.sqlite3_open(&char(path.str), &conn.handle) != sqlite_ok {
		message := conn.message()
		C.sqlite3_close(conn.handle)
		return db.DriverError{
			message: 'sqlite: can\'t open ${path}: ${message}'
			failure: .connection_failure
		}
	}
	C.sqlite3_extended_result_codes(conn.handle, 1)
	// A writer waits up to five seconds for another connection's lock.
	C.sqlite3_busy_timeout(conn.handle, 5000)
	// By default SQLite reads "titel" as the string 'titel' when no column
	// has that name, so a misspelled column matches nothing instead of
	// failing. Turn that off, so a typo is an error as on other databases.
	C.sqlite3_db_config(conn.handle, sqlite_dbconfig_dqs_dml, 0, unsafe { nil })
	C.sqlite3_db_config(conn.handle, sqlite_dbconfig_dqs_ddl, 0, unsafe { nil })
	// SQLite enforces foreign keys only when asked, per connection.
	conn.script('pragma foreign_keys = on')!
	if !is_memory(path) {
		// Write-ahead logging lets readers work while one connection writes.
		conn.script('pragma journal_mode = wal') or {}
	}
	return conn
}

// alive is always true: a SQLite connection is a file handle, which no
// server can close.
pub fn (c &Conn) alive() bool {
	return c.handle != unsafe { nil }
}

// opened_at is when the connection opened.
pub fn (c &Conn) opened_at() time.Time {
	return c.opened
}

pub fn (mut c Conn) close() {
	c.live.lock()
	if c.handle != unsafe { nil } {
		C.sqlite3_close(c.handle)
		c.handle = unsafe { nil }
	}
	c.live.unlock()
}

// interrupt stops the statement that runs now: SQLite's own call for
// another thread.
pub fn (mut c Conn) interrupt() {
	c.live.lock()
	if c.handle != unsafe { nil } {
		C.sqlite3_interrupt(c.handle)
	}
	c.live.unlock()
}

fn (c &Conn) message() string {
	return unsafe { cstring_to_vstring(C.sqlite3_errmsg(c.handle)) }
}

// failure turns SQLite's extended result code into a kind of failure.
fn (c &Conn) failure() db.DriverError {
	code := C.sqlite3_extended_errcode(c.handle)
	kind := match code {
		2067, 1555, 2579 { db.Failure.unique_violation } // unique, primary key, rowid
		787 { db.Failure.foreign_key_violation }
		275 { db.Failure.check_violation }
		1299 { db.Failure.not_null_violation }
		3091, 20 { db.Failure.invalid_value } // datatype, mismatch
		else {
			match code & 0xff {
				5, 6 { db.Failure.lock_timeout } // busy, locked
				14 { db.Failure.connection_failure } // can't open
				else { db.Failure.other }
			}
		}
	}
	// The kind is what SQLite's code says; the error has no code of its
	// own, as the Go port's SQLite driver gives none, so a failed
	// statement's span is "database error" with error.type _OTHER.
	return db.DriverError{
		message: c.message()
		failure: kind
	}
}

fn (c &Conn) compile(stmt string) !&C.sqlite3_stmt {
	mut prepared := &C.sqlite3_stmt(unsafe { nil })
	if C.sqlite3_prepare_v2(c.handle, &char(stmt.str), stmt.len, &prepared, unsafe { nil }) != sqlite_ok {
		return c.failure()
	}
	return prepared
}

fn (c &Conn) start(stmt string, args []db.Value) !&C.sqlite3_stmt {
	prepared := c.compile(stmt)!
	c.bind(prepared, args) or {
		C.sqlite3_finalize(prepared)
		return err
	}
	return prepared
}

// bind sets a compiled statement's values.
fn (c &Conn) bind(prepared &C.sqlite3_stmt, args []db.Value) ! {
	for i, arg in args {
		idx := i + 1
		rc := match arg {
			db.Null {
				C.sqlite3_bind_null(prepared, idx)
			}
			i64 {
				C.sqlite3_bind_int64(prepared, idx, arg)
			}
			int {
				C.sqlite3_bind_int64(prepared, idx, i64(arg))
			}
			u64 {
				C.sqlite3_bind_int64(prepared, idx, i64(arg))
			}
			bool {
				C.sqlite3_bind_int64(prepared, idx, if arg { i64(1) } else { i64(0) })
			}
			f64 {
				C.sqlite3_bind_double(prepared, idx, arg)
			}
			string {
				C.sqlite3_bind_text(prepared, idx, &char(arg.str), arg.len, sqlite_transient)
			}
			[]u8 {
				C.sqlite3_bind_blob(prepared, idx, arg.data, arg.len, sqlite_transient)
			}
			time.Time {
				text := db.format_time(arg)
				C.sqlite3_bind_text(prepared, idx, &char(text.str), text.len, sqlite_transient)
			}
			else {
				return db.DriverError{
					message: 'sqlite: a list, an expression or a subquery reached the driver as a value: the query builder and db.prepare write those into the statement'
				}
			}
		}
		if rc != sqlite_ok {
			return c.failure()
		}
	}
}

fn columns_of(prepared &C.sqlite3_stmt) []string {
	n := C.sqlite3_column_count(prepared)
	mut columns := []string{cap: n}
	for i in 0 .. n {
		columns << unsafe { cstring_to_vstring(C.sqlite3_column_name(prepared, i)) }
	}
	return columns
}

// values_of reads the row a statement stepped to.
fn values_of(prepared &C.sqlite3_stmt, n int) []db.Value {
	mut values := []db.Value{cap: n}
	for i in 0 .. n {
		values << match C.sqlite3_column_type(prepared, i) {
			sqlite_integer {
				db.Value(C.sqlite3_column_int64(prepared, i))
			}
			sqlite_float {
				db.Value(C.sqlite3_column_double(prepared, i))
			}
			sqlite_text {
				size := C.sqlite3_column_bytes(prepared, i)
				text := C.sqlite3_column_text(prepared, i)
				db.Value(unsafe { text.vstring_with_len(size).clone() })
			}
			sqlite_blob {
				size := C.sqlite3_column_bytes(prepared, i)
				blob := C.sqlite3_column_blob(prepared, i)
				db.Value(if size > 0 { unsafe { (&u8(blob)).vbytes(size).clone() } } else { []u8{} })
			}
			else {
				db.Value(db.Null{})
			}
		}
	}
	return values
}

// read_all steps through every row of a bound statement.
fn (c &Conn) read_all(prepared &C.sqlite3_stmt) !db.RowSet {
	columns := columns_of(prepared)
	mut found := []db.Row{}
	for {
		rc := C.sqlite3_step(prepared)
		if rc == sqlite_done {
			break
		}
		if rc != sqlite_row {
			return c.failure()
		}
		found << db.Row{
			columns: columns
			values:  values_of(prepared, columns.len)
		}
	}
	return db.RowSet{
		columns: columns
		rows:    found
	}
}

// run_to_end steps a bound statement to its end and reports its changes.
fn (c &Conn) run_to_end(prepared &C.sqlite3_stmt) !db.Result {
	for {
		rc := C.sqlite3_step(prepared)
		if rc == sqlite_done {
			break
		}
		if rc != sqlite_row {
			return c.failure()
		}
	}
	return db.Result{
		rows_affected:  C.sqlite3_changes(c.handle)
		last_insert_id: C.sqlite3_last_insert_rowid(c.handle)
	}
}

pub fn (mut c Conn) query(stmt string, args []db.Value) !db.RowSet {
	prepared := c.start(stmt, args)!
	defer {
		C.sqlite3_finalize(prepared)
	}
	return c.read_all(prepared)
}

pub fn (mut c Conn) exec(stmt string, args []db.Value) !db.Result {
	prepared := c.start(stmt, args)!
	defer {
		C.sqlite3_finalize(prepared)
	}
	return c.run_to_end(prepared)
}

// query_sets returns the result set of each statement: one for a
// statement with values, and one each for statements without values
// separated by semicolons.
pub fn (mut c Conn) query_sets(stmt string, args []db.Value) ![]db.RowSet {
	if args.len > 0 {
		return [c.query(stmt, args)!]
	}
	mut sets := []db.RowSet{}
	mut rest := &char(stmt.str)
	mut left := stmt.len
	for left > 0 {
		mut prepared := &C.sqlite3_stmt(unsafe { nil })
		mut tail := &char(unsafe { nil })
		if C.sqlite3_prepare_v2(c.handle, rest, left, &prepared, &tail) != sqlite_ok {
			return c.failure()
		}
		left -= int(u64(tail) - u64(rest))
		rest = tail
		if prepared == unsafe { nil } {
			// Only white space or a comment was left.
			continue
		}
		found := c.read_all(prepared) or {
			C.sqlite3_finalize(prepared)
			return err
		}
		C.sqlite3_finalize(prepared)
		if found.columns.len > 0 {
			sets << found
		}
	}
	return sets
}

pub fn (mut c Conn) stream(stmt string, args []db.Value) !db.Rows {
	prepared := c.start(stmt, args)!
	return &Rows{
		conn:     c
		prepared: prepared
		names:    columns_of(prepared)
		owned:    true
	}
}

// Rows steps through a statement's rows as they are read.
@[heap]
struct Rows {
mut:
	conn     &Conn = unsafe { nil }
	prepared &C.sqlite3_stmt = unsafe { nil }
	names    []string
	current  db.Row
	// owned rows finalize their statement; a prepared statement's rows
	// only reset it.
	owned bool
	done  bool
}

pub fn (r &Rows) columns() []string {
	return r.names
}

pub fn (mut r Rows) next() !bool {
	if r.done {
		return false
	}
	rc := C.sqlite3_step(r.prepared)
	if rc == sqlite_done {
		r.close()
		return false
	}
	if rc != sqlite_row {
		failure := r.conn.failure()
		r.close()
		return failure
	}
	r.current = db.Row{
		columns: r.names
		values:  values_of(r.prepared, r.names.len)
	}
	return true
}

pub fn (r &Rows) row() db.Row {
	return r.current
}

pub fn (mut r Rows) close() {
	if r.done {
		return
	}
	r.done = true
	if r.owned {
		C.sqlite3_finalize(r.prepared)
	} else {
		C.sqlite3_reset(r.prepared)
		C.sqlite3_clear_bindings(r.prepared)
	}
}

pub fn (mut c Conn) prepare(stmt string) !db.Statement {
	return &Statement{
		conn:     c
		prepared: c.compile(stmt)!
	}
}

// Statement is a statement SQLite compiled once, which runs again with
// other values.
@[heap]
struct Statement {
mut:
	conn     &Conn = unsafe { nil }
	prepared &C.sqlite3_stmt = unsafe { nil }
}

fn (mut s Statement) ready(args []db.Value) ! {
	C.sqlite3_reset(s.prepared)
	C.sqlite3_clear_bindings(s.prepared)
	s.conn.bind(s.prepared, args)!
}

pub fn (mut s Statement) query(args []db.Value) !db.RowSet {
	s.ready(args)!
	defer {
		C.sqlite3_reset(s.prepared)
	}
	return s.conn.read_all(s.prepared)
}

pub fn (mut s Statement) exec(args []db.Value) !db.Result {
	s.ready(args)!
	defer {
		C.sqlite3_reset(s.prepared)
	}
	return s.conn.run_to_end(s.prepared)
}

pub fn (mut s Statement) stream(args []db.Value) !db.Rows {
	s.ready(args)!
	return &Rows{
		conn:     s.conn
		prepared: s.prepared
		names:    columns_of(s.prepared)
	}
}

pub fn (mut s Statement) close() {
	if s.prepared != unsafe { nil } {
		C.sqlite3_finalize(s.prepared)
		s.prepared = unsafe { nil }
	}
}

pub fn (mut c Conn) script(stmt string) ! {
	if C.sqlite3_exec(c.handle, &char(stmt.str), unsafe { nil }, unsafe { nil }, unsafe { nil }) != sqlite_ok {
		return c.failure()
	}
}
