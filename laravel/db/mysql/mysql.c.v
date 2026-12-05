// Module mysql is Laravel's MySQL and MariaDB driver, on the C client
// library. It needs that library and its headers: libmysqlclient-dev or
// libmariadb-dev on Debian and Ubuntu, or mysql-client or
// mariadb-connector-c from Homebrew on macOS.
//
// List it in your application's drivers, and set DATABASE_URL. Use the
// mariadb:// scheme for a MariaDB server, so Laravel writes SQL that
// MariaDB accepts:
//
//	DATABASE_URL=mysql://root:secret@127.0.0.1:3306/laravel
//	DATABASE_URL=mariadb://root@127.0.0.1/laravel?tls=true
module mysql

import net.urllib
import sync
import time
import laravel.db

// When both client libraries are installed, MySQL's is used; build with
// `-d laravel_libmariadb` to use MariaDB's instead.
$if laravel_libmariadb ? {
	#pkgconfig libmariadb
} $else $if $pkgconfig('mysqlclient') {
	#pkgconfig mysqlclient
} $else $if $pkgconfig('libmariadb') {
	#pkgconfig libmariadb
} $else $if $pkgconfig('mariadb') {
	#pkgconfig mariadb
} $else {
	#flag linux -I$when_first_existing('/usr/include/mysql','/usr/include/mariadb','/usr/local/include/mysql','/usr/local/include/mariadb')
	#flag linux $when_first_existing('/usr/lib/x86_64-linux-gnu/libmysqlclient.so','/usr/lib/aarch64-linux-gnu/libmysqlclient.so','/usr/lib64/libmysqlclient.so','/usr/lib/libmysqlclient.so','/usr/lib/x86_64-linux-gnu/libmariadb.so','/usr/lib/aarch64-linux-gnu/libmariadb.so','/usr/lib64/libmariadb.so','/usr/lib/libmariadb.so')
	#flag darwin -I$when_first_existing('/opt/homebrew/opt/mysql-client/include/mysql','/opt/homebrew/opt/mariadb-connector-c/include/mariadb','/opt/homebrew/include/mysql','/opt/homebrew/include/mariadb','/usr/local/opt/mysql-client/include/mysql','/usr/local/opt/mariadb-connector-c/include/mariadb','/usr/local/include/mysql','/usr/local/include/mariadb')
	#flag darwin $when_first_existing('/opt/homebrew/opt/mysql-client/lib/libmysqlclient.dylib','/opt/homebrew/opt/mariadb-connector-c/lib/libmariadb.dylib','/opt/homebrew/lib/libmysqlclient.dylib','/opt/homebrew/lib/libmariadb.dylib','/usr/local/opt/mysql-client/lib/libmysqlclient.dylib','/usr/local/opt/mariadb-connector-c/lib/libmariadb.dylib','/usr/local/lib/libmysqlclient.dylib','/usr/local/lib/libmariadb.dylib')
}
#include <mysql.h> # Install the MySQL or MariaDB client library's development headers
#include "@VMODROOT/db/mysql/shim.h"
#include "@VMODROOT/db/socket_alive.h"

@[typedef]
struct C.MYSQL {}

@[typedef]
struct C.MYSQL_RES {}

@[typedef]
struct C.MYSQL_STMT {}

@[typedef]
struct C.MYSQL_FIELD {
	name      &char
	type      int
	flags     u32
	charsetnr u32
}

@[typedef]
struct C.laravel_params {}

@[typedef]
struct C.laravel_columns {}

fn C.mysql_library_init(int, voidptr, voidptr) int
fn C.mysql_thread_init() bool
fn C.mysql_init(&C.MYSQL) &C.MYSQL
fn C.mysql_real_connect(&C.MYSQL, &char, &char, &char, &char, u32, &char, u64) &C.MYSQL
fn C.mysql_close(&C.MYSQL)
fn C.mysql_errno(&C.MYSQL) u32
fn C.mysql_error(&C.MYSQL) &char
fn C.mysql_sqlstate(&C.MYSQL) &char
fn C.mysql_real_query(&C.MYSQL, &char, u64) int
fn C.mysql_store_result(&C.MYSQL) &C.MYSQL_RES
fn C.mysql_field_count(&C.MYSQL) u32
fn C.mysql_num_fields(&C.MYSQL_RES) u32
fn C.mysql_fetch_row(&C.MYSQL_RES) &&char
fn C.mysql_free_result(&C.MYSQL_RES)
fn C.mysql_affected_rows(&C.MYSQL) u64
fn C.mysql_insert_id(&C.MYSQL) u64
fn C.mysql_next_result(&C.MYSQL) int
fn C.mysql_set_server_option(&C.MYSQL, int) int
fn C.mysql_stmt_init(&C.MYSQL) &C.MYSQL_STMT
fn C.mysql_stmt_prepare(&C.MYSQL_STMT, &char, u64) int
fn C.mysql_stmt_param_count(&C.MYSQL_STMT) u64
fn C.mysql_stmt_bind_param(&C.MYSQL_STMT, voidptr) bool
fn C.mysql_stmt_execute(&C.MYSQL_STMT) int
fn C.mysql_stmt_result_metadata(&C.MYSQL_STMT) &C.MYSQL_RES
fn C.mysql_stmt_store_result(&C.MYSQL_STMT) int
fn C.mysql_stmt_fetch(&C.MYSQL_STMT) int
fn C.mysql_stmt_close(&C.MYSQL_STMT) bool
fn C.mysql_stmt_errno(&C.MYSQL_STMT) u32
fn C.mysql_stmt_error(&C.MYSQL_STMT) &char
fn C.mysql_stmt_sqlstate(&C.MYSQL_STMT) &char
fn C.mysql_stmt_affected_rows(&C.MYSQL_STMT) u64
fn C.mysql_stmt_insert_id(&C.MYSQL_STMT) u64
fn C.mysql_stmt_next_result(&C.MYSQL_STMT) int
fn C.mysql_stmt_free_result(&C.MYSQL_STMT) bool
fn C.mysql_stmt_reset(&C.MYSQL_STMT) bool
fn C.mysql_use_result(&C.MYSQL) &C.MYSQL_RES
fn C.laravel_column_refetch(&C.MYSQL_STMT, &C.laravel_columns, u32) int
fn C.laravel_socket_shutdown(i64)

fn C.laravel_mysql_socket(&C.MYSQL) i64
fn C.laravel_socket_alive(i64) int
fn C.laravel_mysql_tls(&C.MYSQL, int) int
fn C.laravel_mysql_timeout(&C.MYSQL, u32) int
fn C.laravel_mysql_charset(&C.MYSQL, &char) int
fn C.laravel_params_new(u32) &C.laravel_params
fn C.laravel_params_free(&C.laravel_params)
fn C.laravel_param_null(&C.laravel_params, u32)
fn C.laravel_param_integer(&C.laravel_params, u32, i64, int)
fn C.laravel_param_float(&C.laravel_params, u32, f64)
fn C.laravel_param_bytes(&C.laravel_params, u32, &char, u64, int)
fn C.laravel_params_binds(&C.laravel_params) voidptr
fn C.laravel_columns_bind(&C.MYSQL_STMT, &C.MYSQL_RES) &C.laravel_columns
fn C.laravel_columns_free(&C.laravel_columns)
fn C.laravel_stmt_update_max_length(&C.MYSQL_STMT) int
fn C.laravel_column_is_null(&C.laravel_columns, u32) int
fn C.laravel_column_truncated(&C.laravel_columns, u32) int
fn C.laravel_column_length(&C.laravel_columns, u32) u64
fn C.laravel_column_bytes(&C.laravel_columns, u32) &char
fn C.laravel_field_at(&C.MYSQL_RES, u32) &C.MYSQL_FIELD
fn C.laravel_row_length(&C.MYSQL_RES, u32) u64
fn C.laravel_row_bytes(&&char, u32) &char

// CLIENT_FOUND_ROWS: an update counts the rows it matches, as PostgreSQL
// and SQLite do, not only the rows it changes.
const client_found_rows = u64(2)
// client_multi_results lets a procedure's call return its result sets.
const client_multi_results = u64(131072)
const multi_statements_on = 0
const multi_statements_off = 1
const no_data = 100
const data_truncated = 101
const unsigned_flag = u32(32)
const binary_charset = u32(63)

// driver is the MySQL and MariaDB driver: `drivers: [mysql.driver]`.
pub const driver = db.Driver{
	name:    'mysql'
	schemes: ['mysql', 'mariadb']
	dialect: fn (scheme string) db.Dialect {
		return if scheme == 'mariadb' { db.Dialect.mariadb } else { db.Dialect.mysql }
	}
	open:    open
}

fn init() {
	// The library's own start-up isn't safe to run from two threads at once.
	C.mysql_library_init(0, unsafe { nil }, unsafe { nil })
}

@[heap]
struct Conn {
mut:
	handle &C.MYSQL = unsafe { nil }
	// socket is the connection's socket, which interrupt shuts from
	// another thread, under live.
	socket i64 = -1
	live   &sync.Mutex = sync.new_mutex()
	// opened is when the connection opened.
	opened time.Time = time.now()
}

// Settings are a connection's settings, read from its URL.
struct Settings {
mut:
	host      string
	port      u32 = 3306
	user      string
	password  string
	database  string
	tls       int = -1 // the client library's default
	timeout   u32 = 10
	charset   string = 'utf8mb4'
	time_zone string = "'+00:00'"
	variables map[string]string
}

// seconds reads a timeout such as 5s, 500ms or 1m, rounded up to a second.
fn seconds(text string) !u32 {
	for unit, scale in {
		'ms': 0.001
		's':  1.0
		'm':  60.0
		'h':  3600.0
	} {
		if text.ends_with(unit) {
			number := text[..text.len - unit.len]
			if number != '' && number.bytes().all(it.is_digit() || it == `.`) {
				total := number.f64() * scale
				return if total <= 0 { u32(0) } else if total < 1 { u32(1) } else { u32(total + 0.999) }
			}
		}
	}
	return error('mysql: the timeout "${text}" needs a number and a unit, such as 5s')
}

fn is_variable_name(name string) bool {
	return name != '' && name.bytes().all(it.is_letter() || it.is_digit() || it in [`_`, `.`, `@`])
}

// parse reads mysql://user:password@host:3306/name?tls=true. The query may
// set tls (true, false, skip-verify or preferred), timeout, charset and
// time_zone; any other name is a session variable to set on each connection.
fn parse(raw string) !Settings {
	url := urllib.parse(raw) or { return error('mysql: the database URL isn\'t valid') }
	mut settings := Settings{
		host:     url.hostname()
		database: url.path.trim_left('/')
	}
	if settings.host == '' {
		return error('mysql: the database URL has no host')
	}
	if url.port() != '' {
		port := url.port().int()
		if port <= 0 || port > 65535 {
			return error('mysql: the database URL\'s port isn\'t valid')
		}
		settings.port = u32(port)
	}
	if user := url.user {
		settings.user = user.username
		settings.password = user.password
	}
	for item in url.query().data {
		match item.key {
			'tls' {
				settings.tls = match item.value {
					'true' { 1 }
					'skip-verify' { 2 }
					'preferred' { 3 }
					'false' { 0 }
					else { return error('mysql: tls is true, false, skip-verify or preferred, not "${item.value}"') }
				}
			}
			'timeout' {
				settings.timeout = seconds(item.value)!
			}
			'charset' {
				settings.charset = item.value
			}
			'time_zone' {
				settings.time_zone = item.value
			}
			else {
				if !is_variable_name(item.key) {
					return error('mysql: "${item.key}" isn\'t an option or a session variable')
				}
				settings.variables[item.key] = item.value
			}
		}
	}
	return settings
}

fn open(options db.Options) !db.Conn {
	settings := parse(options.url)!
	C.mysql_thread_init()
	handle := C.mysql_init(unsafe { nil })
	if handle == unsafe { nil } {
		return db.DriverError{
			message: 'mysql: out of memory'
			failure: .connection_failure
		}
	}
	C.laravel_mysql_timeout(handle, settings.timeout)
	C.laravel_mysql_charset(handle, &char(settings.charset.str))
	if settings.tls >= 0 {
		C.laravel_mysql_tls(handle, settings.tls)
	}
	database := if settings.database == '' { &char(unsafe { nil }) } else { &char(settings.database.str) }
	if C.mysql_real_connect(handle, &char(settings.host.str), &char(settings.user.str),
		&char(settings.password.str), database, settings.port, unsafe { nil }, client_found_rows | client_multi_results) == unsafe { nil } {
		code := C.mysql_errno(handle)
		message := unsafe { cstring_to_vstring(C.mysql_error(handle)) }
		C.mysql_close(handle)
		return db.DriverError{
			message: 'mysql: ${message}'
			failure: if code == 1049 { db.Failure.missing_database } else { db.Failure.connection_failure }
			code:    code.str()
		}
	}
	mut conn := &Conn{
		handle: handle
		socket: C.laravel_mysql_socket(handle)
	}
	// Times are written and read in UTC, so the session's zone is UTC too
	// and CURRENT_TIMESTAMP is the time the application reads back.
	mut statements := ['set time_zone = ${settings.time_zone}']
	for name, value in settings.variables {
		statements << 'set ${name} = ${value}'
	}
	for statement in statements {
		conn.exec(statement, []db.Value{}) or {
			conn.close()
			return err
		}
	}
	return conn
}

// alive reports whether the server still holds the connection open.
pub fn (c &Conn) alive() bool {
	if c.handle == unsafe { nil } {
		return false
	}
	return C.laravel_socket_alive(C.laravel_mysql_socket(c.handle)) == 1
}

// opened_at is when the connection opened.
pub fn (c &Conn) opened_at() time.Time {
	return c.opened
}

pub fn (mut c Conn) close() {
	c.live.lock()
	if c.handle != unsafe { nil } {
		C.mysql_thread_init()
		C.mysql_close(c.handle)
		c.handle = unsafe { nil }
		c.socket = -1
	}
	c.live.unlock()
}

// interrupt ends the connection's socket, as the Go driver closes its
// connection to cancel: the statement fails with a lost connection, and
// the pool doesn't keep the connection.
pub fn (mut c Conn) interrupt() {
	c.live.lock()
	C.laravel_socket_shutdown(c.socket)
	c.live.unlock()
}

// failure_of turns the server's or the client's error number into a kind
// of failure.
fn failure_of(code u32) db.Failure {
	return match code {
		1062 { db.Failure.unique_violation }
		1451, 1452 { db.Failure.foreign_key_violation }
		1048 { db.Failure.not_null_violation }
		1213 { db.Failure.deadlock }
		// a lock wait that timed out, or a NOWAIT read of a locked row
		1205, 3572 { db.Failure.lock_timeout }
		1049 { db.Failure.missing_database }
		// access denied to the database, or for the user
		1044, 1045 { db.Failure.connection_failure }
		// a number out of range, or a value its column's type can't read
		1264, 1292, 1366 { db.Failure.invalid_value }
		// MySQL's and MariaDB's check constraint violations
		3819, 4025 { db.Failure.check_violation }
		// The server went away or lost the connection, is shutting down,
		// or is a replica now and refuses writes under --read-only.
		2006, 2013, 1053, 1290, 1836, 1927 { db.Failure.lost_connection }
		else { db.Failure.other }
	}
}

fn (c &Conn) failure() db.DriverError {
	code := C.mysql_errno(c.handle)
	return db.DriverError{
		message: unsafe { cstring_to_vstring(C.mysql_error(c.handle)) }
		failure: failure_of(code)
		code:    code.str()
	}
}

fn statement_failure(stmt &C.MYSQL_STMT) db.DriverError {
	code := C.mysql_stmt_errno(stmt)
	return db.DriverError{
		message: unsafe { cstring_to_vstring(C.mysql_stmt_error(stmt)) }
		failure: failure_of(code)
		code:    code.str()
	}
}

// convert turns a column's text into a value of the column's type.
fn convert(field &C.MYSQL_FIELD, bytes &char, length u64) db.Value {
	text := unsafe { (&u8(bytes)).vstring_with_len(int(length)).clone() }
	match field.type {
		// tiny, short, long, longlong, int24 and year
		1, 2, 3, 8, 9, 13 {
			if field.flags & unsigned_flag != 0 {
				number := text.u64()
				if number > u64(max_i64) {
					return db.Value(number)
				}
				return db.Value(i64(number))
			}
			return db.Value(text.i64())
		}
		// float and double
		4, 5 {
			return db.Value(text.f64())
		}
		// timestamp and datetime
		7, 12 {
			if parsed := db.parse_time(text) {
				return db.Value(parsed)
			}
			return db.Value(text)
		}
		else {
			// tiny, medium, long and plain blobs, and (var)binary strings
			if field.charsetnr == binary_charset && field.type in [249, 250, 251, 252, 253, 254] {
				return db.Value(text.bytes())
			}
			return db.Value(text)
		}
	}
}

fn columns_of(meta &C.MYSQL_RES) []string {
	count := C.mysql_num_fields(meta)
	mut columns := []string{cap: int(count)}
	for i in 0 .. count {
		columns << unsafe { cstring_to_vstring(C.laravel_field_at(meta, i).name) }
	}
	return columns
}

// Outcome is what a statement did: the rows it returned, and how many it
// changed.
struct Outcome {
mut:
	columns []string
	rows    []db.Row
	result  db.Result
}

// read_result reads the result of the statement that just ran as text.
fn (mut c Conn) read_result() !Outcome {
	mut outcome := Outcome{}
	result := C.mysql_store_result(c.handle)
	if result == unsafe { nil } {
		if C.mysql_field_count(c.handle) != 0 {
			return c.failure()
		}
		outcome.result = db.Result{
			rows_affected:  i64(C.mysql_affected_rows(c.handle))
			last_insert_id: i64(C.mysql_insert_id(c.handle))
		}
		return outcome
	}
	defer {
		C.mysql_free_result(result)
	}
	columns := columns_of(result)
	outcome.columns = columns
	for {
		row := C.mysql_fetch_row(result)
		if row == unsafe { nil } {
			break
		}
		outcome.rows << db.Row{
			columns: columns
			values:  text_values(result, row, columns.len)
		}
	}
	if C.mysql_errno(c.handle) != 0 {
		return c.failure()
	}
	return outcome
}

fn text_values(result &C.MYSQL_RES, row &&char, count int) []db.Value {
	mut values := []db.Value{cap: count}
	for i in 0 .. u32(count) {
		bytes := C.laravel_row_bytes(row, i)
		if bytes == unsafe { nil } {
			values << db.Value(db.Null{})
			continue
		}
		values << convert(C.laravel_field_at(result, i), bytes, C.laravel_row_length(result,
			i))
	}
	return values
}

// read_results reads every result of a text statement, a procedure's
// call or several statements, even after one fails, so the connection is
// ready for its next statement.
fn (mut c Conn) read_results() ![]Outcome {
	mut outcomes := []Outcome{}
	mut failed := ?IError(none)
	for {
		if failed == none {
			outcome := c.read_result() or {
				failed = err
				Outcome{}
			}
			if failed == none {
				outcomes << outcome
			}
		} else {
			if result := c.store_quietly() {
				C.mysql_free_result(result)
			}
		}
		status := C.mysql_next_result(c.handle)
		if status == -1 {
			break
		}
		if status > 0 {
			if failed == none {
				failed = IError(c.failure())
			}
			break
		}
	}
	if problem := failed {
		return problem
	}
	return outcomes
}

fn (mut c Conn) store_quietly() ?&C.MYSQL_RES {
	result := C.mysql_store_result(c.handle)
	if result == unsafe { nil } {
		return none
	}
	return result
}

// compile prepares a statement on the server.
fn (mut c Conn) compile(stmt string) !&C.MYSQL_STMT {
	statement := C.mysql_stmt_init(c.handle)
	if statement == unsafe { nil } {
		return c.failure()
	}
	if C.mysql_stmt_prepare(statement, &char(stmt.str), u64(stmt.len)) != 0 {
		failure := statement_failure(statement)
		C.mysql_stmt_close(statement)
		return failure
	}
	return statement
}

// execute binds a prepared statement's values and runs it.
fn execute(statement &C.MYSQL_STMT, args []db.Value) ! {
	expected := int(C.mysql_stmt_param_count(statement))
	if expected != args.len {
		return db.DriverError{
			message: 'mysql: the statement has ${expected} placeholders, but ${args.len} values'
		}
	}
	params := C.laravel_params_new(u32(args.len))
	if params == unsafe { nil } {
		return db.DriverError{
			message: 'mysql: out of memory'
		}
	}
	defer {
		C.laravel_params_free(params)
	}
	// The texts stay alive here until the statement has run.
	mut texts := []string{cap: args.len}
	for i, arg in args {
		at := u32(i)
		match arg {
			db.Null {
				C.laravel_param_null(params, at)
			}
			bool {
				C.laravel_param_integer(params, at, if arg { i64(1) } else { i64(0) }, 0)
			}
			i64 {
				C.laravel_param_integer(params, at, arg, 0)
			}
			int {
				C.laravel_param_integer(params, at, i64(arg), 0)
			}
			u64 {
				C.laravel_param_integer(params, at, i64(arg), 1)
			}
			f64 {
				C.laravel_param_float(params, at, arg)
			}
			string {
				C.laravel_param_bytes(params, at, &char(arg.str), u64(arg.len), 0)
			}
			[]u8 {
				C.laravel_param_bytes(params, at, &char(arg.data), u64(arg.len), 1)
			}
			time.Time {
				texts << db.format_time(arg)
				text := texts[texts.len - 1]
				C.laravel_param_bytes(params, at, &char(text.str), u64(text.len), 0)
			}
			else {
				return db.DriverError{
					message: 'mysql: a list, an expression or a subquery reached the driver as a value: the query builder and db.prepare write those into the statement'
				}
			}
		}
	}
	if args.len > 0 && C.mysql_stmt_bind_param(statement, C.laravel_params_binds(params)) {
		return statement_failure(statement)
	}
	if C.mysql_stmt_execute(statement) != 0 {
		return statement_failure(statement)
	}
}

// fetch_row reads the row a statement fetched, growing a buffer that cut
// a value short.
fn fetch_row(statement &C.MYSQL_STMT, meta &C.MYSQL_RES, bound &C.laravel_columns, columns []string) ![]db.Value {
	mut values := []db.Value{cap: columns.len}
	for i in 0 .. u32(columns.len) {
		if C.laravel_column_is_null(bound, i) == 1 {
			values << db.Value(db.Null{})
			continue
		}
		if C.laravel_column_truncated(bound, i) == 1 {
			if C.laravel_column_refetch(statement, bound, i) != 0 {
				return statement_failure(statement)
			}
		}
		values << convert(C.laravel_field_at(meta, i), C.laravel_column_bytes(bound, i),
			C.laravel_column_length(bound, i))
	}
	return values
}

// read_set reads the result a prepared statement is at, stored whole.
fn read_set(statement &C.MYSQL_STMT) !Outcome {
	mut outcome := Outcome{}
	meta := C.mysql_stmt_result_metadata(statement)
	if meta == unsafe { nil } {
		if C.mysql_stmt_errno(statement) != 0 {
			return statement_failure(statement)
		}
		outcome.result = db.Result{
			rows_affected:  i64(C.mysql_stmt_affected_rows(statement))
			last_insert_id: i64(C.mysql_stmt_insert_id(statement))
		}
		return outcome
	}
	defer {
		C.mysql_free_result(meta)
	}
	if C.mysql_stmt_store_result(statement) != 0 {
		return statement_failure(statement)
	}
	bound := C.laravel_columns_bind(statement, meta)
	if bound == unsafe { nil } {
		return db.DriverError{
			message: 'mysql: the result\'s columns couldn\'t be bound'
		}
	}
	defer {
		C.laravel_columns_free(bound)
	}
	columns := columns_of(meta)
	outcome.columns = columns
	for {
		status := C.mysql_stmt_fetch(statement)
		if status == no_data {
			break
		}
		if status != 0 && status != data_truncated {
			return statement_failure(statement)
		}
		outcome.rows << db.Row{
			columns: columns
			values:  fetch_row(statement, meta, bound, columns)!
		}
	}
	C.mysql_stmt_free_result(statement)
	return outcome
}

// read_sets reads every result of a prepared statement that ran: one,
// or a procedure call's several.
fn read_sets(statement &C.MYSQL_STMT) ![]Outcome {
	mut outcomes := []Outcome{}
	for {
		outcomes << read_set(statement)!
		status := C.mysql_stmt_next_result(statement)
		if status == -1 {
			break
		}
		if status > 0 {
			return statement_failure(statement)
		}
	}
	return outcomes
}

// prepared runs a statement with its values bound, so no value is ever
// part of the SQL.
fn (mut c Conn) prepared(stmt string, args []db.Value) ![]Outcome {
	statement := c.compile(stmt)!
	defer {
		C.mysql_stmt_close(statement)
	}
	C.laravel_stmt_update_max_length(statement)
	execute(statement, args)!
	return read_sets(statement)
}

// run runs a statement and returns each of its results.
fn (mut c Conn) run(stmt string, args []db.Value) ![]Outcome {
	C.mysql_thread_init()
	// MySQL prepares only some statements (not begin or savepoint, for
	// one), so a statement without values runs as text.
	if args.len == 0 {
		if C.mysql_real_query(c.handle, &char(stmt.str), u64(stmt.len)) != 0 {
			return c.failure()
		}
		return c.read_results()
	}
	return c.prepared(stmt, args)
}

fn first(outcomes []Outcome) Outcome {
	return if outcomes.len > 0 { outcomes[0] } else { Outcome{} }
}

pub fn (mut c Conn) query(stmt string, args []db.Value) !db.RowSet {
	outcome := first(c.run(stmt, args)!)
	return db.RowSet{
		columns: outcome.columns
		rows:    outcome.rows
	}
}

pub fn (mut c Conn) exec(stmt string, args []db.Value) !db.Result {
	return first(c.run(stmt, args)!).result
}

// query_sets returns each result set a statement returned, such as a
// procedure's, leaving out the status a call ends with.
pub fn (mut c Conn) query_sets(stmt string, args []db.Value) ![]db.RowSet {
	mut outcomes := []Outcome{}
	if args.len == 0 {
		// Several statements without values return a set each, so the
		// connection accepts more than one statement for this call.
		C.mysql_thread_init()
		if C.mysql_set_server_option(c.handle, multi_statements_on) != 0 {
			return c.failure()
		}
		defer {
			C.mysql_set_server_option(c.handle, multi_statements_off)
		}
		if C.mysql_real_query(c.handle, &char(stmt.str), u64(stmt.len)) != 0 {
			return c.failure()
		}
		outcomes = c.read_results()!
	} else {
		outcomes = c.run(stmt, args)!
	}
	mut sets := []db.RowSet{}
	for outcome in outcomes {
		if outcome.columns.len > 0 {
			sets << db.RowSet{
				columns: outcome.columns
				rows:    outcome.rows
			}
		}
	}
	return sets
}

pub fn (mut c Conn) stream(stmt string, args []db.Value) !db.Rows {
	C.mysql_thread_init()
	if args.len == 0 {
		if C.mysql_real_query(c.handle, &char(stmt.str), u64(stmt.len)) != 0 {
			return c.failure()
		}
		result := C.mysql_use_result(c.handle)
		if result == unsafe { nil } {
			if C.mysql_field_count(c.handle) != 0 {
				return c.failure()
			}
			c.read_results()!
			return &TextRows{
				conn: c
				done: true
			}
		}
		return &TextRows{
			conn:   c
			result: result
			names:  columns_of(result)
		}
	}
	statement := c.compile(stmt)!
	return start_rows(c, statement, args, true) or {
		C.mysql_stmt_close(statement)
		return err
	}
}

// TextRows reads a text statement's rows as the server sends them.
@[heap]
struct TextRows {
mut:
	conn    &Conn = unsafe { nil }
	result  &C.MYSQL_RES = unsafe { nil }
	names   []string
	current db.Row
	done    bool
}

pub fn (r &TextRows) columns() []string {
	return r.names
}

pub fn (mut r TextRows) next() !bool {
	if r.done {
		return false
	}
	row := C.mysql_fetch_row(r.result)
	if row == unsafe { nil } {
		failed := C.mysql_errno(r.conn.handle) != 0
		failure := r.conn.failure()
		r.close()
		if failed {
			return failure
		}
		return false
	}
	r.current = db.Row{
		columns: r.names
		values:  text_values(r.result, row, r.names.len)
	}
	return true
}

pub fn (r &TextRows) row() db.Row {
	return r.current
}

pub fn (mut r TextRows) close() {
	if r.done {
		return
	}
	r.done = true
	// Freeing the result reads the rows left; the results after it are
	// read too, so the connection is ready for its next statement.
	C.mysql_free_result(r.result)
	for C.mysql_next_result(r.conn.handle) == 0 {
		if result := r.conn.store_quietly() {
			C.mysql_free_result(result)
		}
	}
}

// start_rows runs a prepared statement and reads its rows as they come.
fn start_rows(c &Conn, statement &C.MYSQL_STMT, args []db.Value, owned bool) !db.Rows {
	execute(statement, args)!
	meta := C.mysql_stmt_result_metadata(statement)
	if meta == unsafe { nil } {
		if C.mysql_stmt_errno(statement) != 0 {
			return statement_failure(statement)
		}
		return &StatementRows{
			conn:      c
			statement: statement
			owned:     owned
			done:      true
		}
	}
	bound := C.laravel_columns_bind(statement, meta)
	if bound == unsafe { nil } {
		C.mysql_free_result(meta)
		return db.DriverError{
			message: 'mysql: the result\'s columns couldn\'t be bound'
		}
	}
	return &StatementRows{
		conn:      c
		statement: statement
		meta:      meta
		bound:     bound
		names:     columns_of(meta)
		owned:     owned
	}
}

// StatementRows reads a prepared statement's rows as the server sends
// them.
@[heap]
struct StatementRows {
mut:
	conn      &Conn = unsafe { nil }
	statement &C.MYSQL_STMT    = unsafe { nil }
	meta      &C.MYSQL_RES     = unsafe { nil }
	bound     &C.laravel_columns = unsafe { nil }
	names     []string
	current   db.Row
	// owned rows close their statement; a prepared statement's rows only
	// reset it.
	owned bool
	done  bool
}

pub fn (r &StatementRows) columns() []string {
	return r.names
}

pub fn (mut r StatementRows) next() !bool {
	if r.done {
		return false
	}
	status := C.mysql_stmt_fetch(r.statement)
	if status == no_data {
		r.close()
		return false
	}
	if status != 0 && status != data_truncated {
		failure := statement_failure(r.statement)
		r.close()
		return failure
	}
	values := fetch_row(r.statement, r.meta, r.bound, r.names) or {
		r.close()
		return err
	}
	r.current = db.Row{
		columns: r.names
		values:  values
	}
	return true
}

pub fn (r &StatementRows) row() db.Row {
	return r.current
}

pub fn (mut r StatementRows) close() {
	if r.done && r.meta == unsafe { nil } && !r.owned {
		return
	}
	r.done = true
	if r.bound != unsafe { nil } {
		C.laravel_columns_free(r.bound)
		r.bound = unsafe { nil }
	}
	if r.meta != unsafe { nil } {
		C.mysql_free_result(r.meta)
		r.meta = unsafe { nil }
	}
	C.mysql_stmt_free_result(r.statement)
	for C.mysql_stmt_next_result(r.statement) == 0 {
		C.mysql_stmt_free_result(r.statement)
	}
	if r.owned {
		C.mysql_stmt_close(r.statement)
		r.owned = false
	} else {
		C.mysql_stmt_reset(r.statement)
	}
}

pub fn (mut c Conn) prepare(stmt string) !db.Statement {
	C.mysql_thread_init()
	statement := c.compile(stmt)!
	C.laravel_stmt_update_max_length(statement)
	return &Statement{
		conn:      c
		statement: statement
	}
}

// Statement is a statement the server prepared once.
@[heap]
struct Statement {
mut:
	conn      &Conn = unsafe { nil }
	statement &C.MYSQL_STMT = unsafe { nil }
}

fn (mut s Statement) run(args []db.Value) ![]Outcome {
	C.mysql_thread_init()
	execute(s.statement, args)!
	return read_sets(s.statement)
}

pub fn (mut s Statement) query(args []db.Value) !db.RowSet {
	outcome := first(s.run(args)!)
	return db.RowSet{
		columns: outcome.columns
		rows:    outcome.rows
	}
}

pub fn (mut s Statement) exec(args []db.Value) !db.Result {
	return first(s.run(args)!).result
}

pub fn (mut s Statement) stream(args []db.Value) !db.Rows {
	C.mysql_thread_init()
	return start_rows(s.conn, s.statement, args, false)
}

pub fn (mut s Statement) close() {
	if s.statement != unsafe { nil } {
		C.mysql_stmt_close(s.statement)
		s.statement = unsafe { nil }
	}
}

// script runs several statements separated by semicolons. The connection
// accepts more than one statement only for this call.
pub fn (mut c Conn) script(stmt string) ! {
	C.mysql_thread_init()
	if C.mysql_set_server_option(c.handle, multi_statements_on) != 0 {
		return c.failure()
	}
	defer {
		C.mysql_set_server_option(c.handle, multi_statements_off)
	}
	if C.mysql_real_query(c.handle, &char(stmt.str), u64(stmt.len)) != 0 {
		return c.failure()
	}
	c.read_results()!
}
