// Module postgres is Laravel's PostgreSQL driver, on libpq. It needs the
// PostgreSQL client library and its headers: libpq-dev on Debian and
// Ubuntu, or libpq from Homebrew on macOS.
//
// List it in your application's drivers, and set DATABASE_URL:
//
//	DATABASE_URL=postgres://postgres@127.0.0.1/laravel
module postgres

import encoding.hex
import net.urllib
import time
import laravel.db

$if $pkgconfig('libpq') {
	#pkgconfig --cflags --libs libpq
} $else {
	#flag -lpq
	#flag linux -I/usr/include/postgresql
	#flag darwin -I/opt/homebrew/opt/libpq/include
	#flag darwin -L/opt/homebrew/opt/libpq/lib
	#flag darwin -I/usr/local/opt/libpq/include
	#flag darwin -L/usr/local/opt/libpq/lib
}
#include <libpq-fe.h>
#include "@VMODROOT/db/socket_alive.h"
#include "@VMODROOT/db/postgres/shim.h"

@[typedef]
struct C.PGconn {}

@[typedef]
struct C.PGresult {}

fn C.PQconnectdb(&char) &C.PGconn
fn C.PQstatus(&C.PGconn) int
fn C.PQerrorMessage(&C.PGconn) &char
fn C.PQfinish(&C.PGconn)
fn C.PQexec(&C.PGconn, &char) &C.PGresult
fn C.PQexecParams(&C.PGconn, &char, int, voidptr, &&char, &int, &int, int) &C.PGresult
fn C.PQresultStatus(&C.PGresult) int
fn C.PQresultErrorField(&C.PGresult, int) &char
fn C.PQresultErrorMessage(&C.PGresult) &char
fn C.PQclear(&C.PGresult)
fn C.PQntuples(&C.PGresult) int
fn C.PQnfields(&C.PGresult) int
fn C.PQfname(&C.PGresult, int) &char
fn C.PQftype(&C.PGresult, int) u32
fn C.PQgetisnull(&C.PGresult, int, int) int
fn C.PQgetvalue(&C.PGresult, int, int) &char
fn C.PQgetlength(&C.PGresult, int, int) int
fn C.PQcmdTuples(&C.PGresult) &char
fn C.PQsocket(&C.PGconn) int
fn C.laravel_socket_alive(i64) int
fn C.laravel_pg_quiet(&C.PGconn)

const connection_ok = 0
const command_ok = 1
const tuples_ok = 2
// PG_DIAG_SQLSTATE and PG_DIAG_MESSAGE_PRIMARY
const diag_sqlstate = int(`C`)
const diag_message = int(`M`)

// The type OIDs whose text needs converting; everything else stays text.
const oid_bool = u32(16)
const oid_bytea = u32(17)
const oid_int8 = u32(20)
const oid_int2 = u32(21)
const oid_int4 = u32(23)
const oid_oid = u32(26)
const oid_float4 = u32(700)
const oid_float8 = u32(701)
const oid_timestamp = u32(1114)
const oid_timestamptz = u32(1184)

// driver is the PostgreSQL driver: `drivers: [postgres.driver]`.
pub const driver = db.Driver{
	name:    'postgres'
	schemes: ['postgres', 'postgresql']
	dialect: fn (_ string) db.Dialect {
		return .postgres
	}
	open:    open
}

@[heap]
struct Conn {
mut:
	handle &C.PGconn = unsafe { nil }
}

// split_time_zone takes the timezone parameter out of a URL's query, since
// the client library doesn't know it, and returns the URL without it and
// the zone, or UTC.
fn split_time_zone(url string) (string, string) {
	if !url.contains('?') {
		return url, 'UTC'
	}
	base := url.all_before('?')
	mut zone := 'UTC'
	mut kept := []string{}
	for pair in url.all_after('?').split('&') {
		if pair.to_lower().starts_with('timezone=') {
			zone = urllib.query_unescape(pair.all_after('=')) or { pair.all_after('=') }
		} else if pair != '' {
			kept << pair
		}
	}
	return if kept.len > 0 { base + '?' + kept.join('&') } else { base }, zone
}

fn open(options db.Options) !db.Conn {
	url, zone := split_time_zone(options.url)
	handle := C.PQconnectdb(&char(url.str))
	if handle == unsafe { nil } || C.PQstatus(handle) != connection_ok {
		message := if handle == unsafe { nil } {
			'out of memory'
		} else {
			unsafe { cstring_to_vstring(C.PQerrorMessage(handle)) }.trim_space()
		}
		if handle != unsafe { nil } {
			C.PQfinish(handle)
		}
		return db.DriverError{
			message: 'postgres: ${message}'
			failure: if message.contains('does not exist') && message.contains('database') {
				db.Failure.missing_database
			} else {
				db.Failure.connection_failure
			}
		}
	}
	C.laravel_pg_quiet(handle)
	mut conn := &Conn{
		handle: handle
	}
	// The session is in UTC unless the URL sets timezone, so
	// CURRENT_TIMESTAMP is the time the application reads back.
	conn.script("set time zone '${zone.replace("'", "''")}'") or {
		conn.close()
		return err
	}
	return conn
}

// alive reports whether the server still holds the connection open.
pub fn (c &Conn) alive() bool {
	if c.handle == unsafe { nil } || C.PQstatus(c.handle) != connection_ok {
		return false
	}
	return C.laravel_socket_alive(i64(C.PQsocket(c.handle))) == 1
}

pub fn (mut c Conn) close() {
	if c.handle != unsafe { nil } {
		C.PQfinish(c.handle)
		c.handle = unsafe { nil }
	}
}

// failure_of turns a SQLSTATE into a kind of failure.
fn failure_of(state string) db.Failure {
	return match state {
		'23505' {
			db.Failure.unique_violation
		}
		'23503' {
			db.Failure.foreign_key_violation
		}
		'23514' {
			db.Failure.check_violation
		}
		'23502' {
			db.Failure.not_null_violation
		}
		// a deadlock, or a serialization conflict
		'40P01', '40001' {
			db.Failure.deadlock
		}
		'55P03' {
			db.Failure.lock_timeout
		}
		'3D000' {
			db.Failure.missing_database
		}
		// invalid text, date, time, or number
		'22P02', '22007', '22008', '22003' {
			db.Failure.invalid_value
		}
		// An administrator or a crash ended the session, the server is
		// starting or stopping, or a demoted primary refuses writes.
		'57P01', '57P02', '57P03', '25006', '08000', '08003', '08006' {
			db.Failure.lost_connection
		}
		else {
			db.Failure.other
		}
	}
}

// check returns the result's error, if the statement failed.
fn (c &Conn) check(res &C.PGresult) ! {
	if res == unsafe { nil } {
		return db.DriverError{
			message: unsafe { cstring_to_vstring(C.PQerrorMessage(c.handle)) }.trim_space()
			failure: .lost_connection
		}
	}
	status := C.PQresultStatus(res)
	if status == command_ok || status == tuples_ok {
		return
	}
	state_ptr := C.PQresultErrorField(res, diag_sqlstate)
	state := if state_ptr != unsafe { nil } { unsafe { cstring_to_vstring(state_ptr) } } else { '' }
	if state == '' && C.PQstatus(c.handle) != connection_ok {
		// The connection broke before the server could answer.
		return db.DriverError{
			message: unsafe { cstring_to_vstring(C.PQerrorMessage(c.handle)) }.trim_space()
			failure: .lost_connection
		}
	}
	message_ptr := C.PQresultErrorField(res, diag_message)
	message := if message_ptr != unsafe { nil } {
		unsafe { cstring_to_vstring(message_ptr) }
	} else {
		unsafe { cstring_to_vstring(C.PQresultErrorMessage(res)) }.trim_space()
	}
	return db.DriverError{
		message: message
		failure: failure_of(state)
		code:    state
	}
}

// run sends a statement with its values as text parameters, which
// PostgreSQL converts to each placeholder's type.
fn (c &Conn) run(stmt string, args []db.Value) !&C.PGresult {
	mut texts := []string{cap: args.len}
	mut values := []&char{cap: args.len}
	for arg in args {
		match arg {
			db.Null {
				texts << ''
				values << &char(unsafe { nil })
				continue
			}
			bool {
				texts << if arg { 'true' } else { 'false' }
			}
			i64 {
				texts << arg.str()
			}
			int {
				texts << arg.str()
			}
			u64 {
				texts << arg.str()
			}
			f64 {
				texts << arg.str()
			}
			string {
				texts << arg
			}
			[]u8 {
				texts << '\\x' + hex.encode(arg)
			}
			time.Time {
				texts << db.format_time(arg)
			}
			else {
				return db.DriverError{
					message: 'postgres: a list, an expression or a subquery reached the driver as a value: the query builder and db.prepare write those into the statement'
				}
			}
		}
		values << &char(texts[texts.len - 1].str)
	}
	res := C.PQexecParams(c.handle, &char(stmt.str), args.len, unsafe { nil }, values.data,
		unsafe { nil }, unsafe { nil }, 0)
	c.check(res) or {
		if res != unsafe { nil } {
			C.PQclear(res)
		}
		return err
	}
	return res
}

fn convert(oid u32, text string) db.Value {
	match oid {
		oid_bool {
			return db.Value(text == 't')
		}
		oid_int2, oid_int4, oid_int8, oid_oid {
			return db.Value(text.i64())
		}
		oid_float4, oid_float8 {
			return db.Value(text.f64())
		}
		oid_bytea {
			if text.starts_with('\\x') {
				return db.Value(hex.decode(text[2..]) or { text.bytes() })
			}
			return db.Value(text.bytes())
		}
		oid_timestamp, oid_timestamptz {
			if parsed := db.parse_time(text) {
				return db.Value(parsed)
			}
			return db.Value(text)
		}
		else {
			return db.Value(text)
		}
	}
}

pub fn (mut c Conn) query(stmt string, args []db.Value) !db.RowSet {
	res := c.run(stmt, args)!
	defer {
		C.PQclear(res)
	}
	fields := C.PQnfields(res)
	mut columns := []string{cap: fields}
	mut oids := []u32{cap: fields}
	for i in 0 .. fields {
		columns << unsafe { cstring_to_vstring(C.PQfname(res, i)) }
		oids << C.PQftype(res, i)
	}
	count := C.PQntuples(res)
	mut found := []db.Row{cap: count}
	for row in 0 .. count {
		mut values := []db.Value{cap: fields}
		for col in 0 .. fields {
			if C.PQgetisnull(res, row, col) == 1 {
				values << db.Value(db.Null{})
				continue
			}
			size := C.PQgetlength(res, row, col)
			text := unsafe { (&u8(C.PQgetvalue(res, row, col))).vstring_with_len(size).clone() }
			values << convert(oids[col], text)
		}
		found << db.Row{
			columns: columns
			values:  values
		}
	}
	return db.RowSet{
		columns: columns
		rows:    found
	}
}

pub fn (mut c Conn) exec(stmt string, args []db.Value) !db.Result {
	res := c.run(stmt, args)!
	defer {
		C.PQclear(res)
	}
	// PostgreSQL has no last insert id: insert_get_id reads `returning id`.
	return db.Result{
		rows_affected: unsafe { cstring_to_vstring(C.PQcmdTuples(res)) }.i64()
	}
}

pub fn (mut c Conn) script(stmt string) ! {
	res := C.PQexec(c.handle, &char(stmt.str))
	defer {
		if res != unsafe { nil } {
			C.PQclear(res)
		}
	}
	c.check(res)!
}
