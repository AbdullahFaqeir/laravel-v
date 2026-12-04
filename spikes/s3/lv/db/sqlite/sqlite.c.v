// Package sqlite is a typed SQLite driver over the C API. V's own db.sqlite
// returns every value as a string (NULL reads as '') and binds every argument
// as text, so we talk to libsqlite3 directly.
module sqlite

import time
import lv.db

#flag -lsqlite3
#include "sqlite3.h"

@[typedef]
struct C.sqlite3 {}

@[typedef]
struct C.sqlite3_stmt {}

fn C.sqlite3_open(&char, &&C.sqlite3) int
fn C.sqlite3_close(&C.sqlite3) int
fn C.sqlite3_errmsg(&C.sqlite3) &char
fn C.sqlite3_prepare_v2(&C.sqlite3, &char, int, &&C.sqlite3_stmt, &&char) int
fn C.sqlite3_finalize(&C.sqlite3_stmt) int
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
const sqlite_null = 5
// SQLITE_TRANSIENT tells SQLite to copy the bound buffer.
const sqlite_transient = voidptr(-1)

pub struct Conn {
mut:
	handle &C.sqlite3 = unsafe { nil }
}

pub fn open(path string) !&Conn {
	mut c := &Conn{}
	if C.sqlite3_open(&char(path.str), &c.handle) != sqlite_ok {
		return error('sqlite: cannot open ${path}')
	}
	return c
}

pub fn (mut c Conn) close() {
	C.sqlite3_close(c.handle)
}

pub fn (c &Conn) dialect() db.Dialect {
	return .sqlite
}

fn (c &Conn) err(stmt_sql string) IError {
	msg := unsafe { cstring_to_vstring(C.sqlite3_errmsg(c.handle)) }
	return error('sqlite: ${msg} (SQL: ${stmt_sql})')
}

fn (c &Conn) prepare(stmt_sql string, args []db.Value) !&C.sqlite3_stmt {
	mut stmt := &C.sqlite3_stmt(unsafe { nil })
	if C.sqlite3_prepare_v2(c.handle, &char(stmt_sql.str), stmt_sql.len, &stmt, unsafe { nil }) != sqlite_ok {
		return c.err(stmt_sql)
	}
	for i, a in args {
		idx := i + 1
		rc := match a {
			db.Null {
				C.sqlite3_bind_null(stmt, idx)
			}
			i64 {
				C.sqlite3_bind_int64(stmt, idx, a)
			}
			bool {
				C.sqlite3_bind_int64(stmt, idx, if a { i64(1) } else { i64(0) })
			}
			f64 {
				C.sqlite3_bind_double(stmt, idx, a)
			}
			string {
				C.sqlite3_bind_text(stmt, idx, &char(a.str), a.len, sqlite_transient)
			}
			[]u8 {
				C.sqlite3_bind_blob(stmt, idx, a.data, a.len, sqlite_transient)
			}
			time.Time {
				s := a.format_ss()
				C.sqlite3_bind_text(stmt, idx, &char(s.str), s.len, sqlite_transient)
			}
		}
		if rc != sqlite_ok {
			C.sqlite3_finalize(stmt)
			return c.err(stmt_sql)
		}
	}
	return stmt
}

pub fn (mut c Conn) query(stmt_sql string, args []db.Value) ![]db.Row {
	stmt := c.prepare(stmt_sql, args)!
	defer {
		C.sqlite3_finalize(stmt)
	}
	n := C.sqlite3_column_count(stmt)
	mut columns := []string{cap: n}
	for i in 0 .. n {
		columns << unsafe { cstring_to_vstring(C.sqlite3_column_name(stmt, i)) }
	}
	mut rows := []db.Row{}
	for {
		rc := C.sqlite3_step(stmt)
		if rc == sqlite_done {
			break
		}
		if rc != sqlite_row {
			return c.err(stmt_sql)
		}
		mut values := []db.Value{cap: n}
		for i in 0 .. n {
			values << match C.sqlite3_column_type(stmt, i) {
				sqlite_integer {
					db.Value(C.sqlite3_column_int64(stmt, i))
				}
				sqlite_float {
					db.Value(C.sqlite3_column_double(stmt, i))
				}
				sqlite_text {
					p := C.sqlite3_column_text(stmt, i)
					db.Value(unsafe { tos_clone(p) })
				}
				sqlite_blob {
					len := C.sqlite3_column_bytes(stmt, i)
					p := C.sqlite3_column_blob(stmt, i)
					db.Value(unsafe { (&u8(p)).vbytes(len).clone() })
				}
				else {
					db.Value(db.Null{})
				}
			}
		}
		rows << db.Row{
			columns: columns
			values:  values
		}
	}
	return rows
}

pub fn (mut c Conn) exec(stmt_sql string, args []db.Value) !db.ExecResult {
	stmt := c.prepare(stmt_sql, args)!
	defer {
		C.sqlite3_finalize(stmt)
	}
	for {
		rc := C.sqlite3_step(stmt)
		if rc == sqlite_done {
			break
		}
		if rc != sqlite_row {
			return c.err(stmt_sql)
		}
	}
	return db.ExecResult{
		rows_affected: C.sqlite3_changes(c.handle)
		last_id:       C.sqlite3_last_insert_rowid(c.handle)
	}
}
