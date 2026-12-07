module db

import time
import laravel.tracing

// Dialect is the SQL a database speaks.
pub enum Dialect {
	sqlite
	postgres
	mysql
	mariadb
}

// Result is what a statement that changes rows reports.
pub struct Result {
pub:
	rows_affected  i64
	last_insert_id i64
}

// RowSet is what a query returned: its rows, and the names of its columns,
// which a result without rows still has.
pub struct RowSet {
pub:
	columns []string
	rows    []Row
}

// Conn is one open connection, which a driver provides. Statements use
// `?` placeholders on SQLite and MySQL and `$1` on PostgreSQL; the values
// are already normalized (see normalize).
pub interface Conn {
	// opened_at is when the connection opened.
	opened_at() time.Time
mut:
	query(stmt string, args []Value) !RowSet
	exec(stmt string, args []Value) !Result
	// script runs several statements separated by semicolons, without
	// binding values.
	script(stmt string) !
	// stream runs a query and reads its rows one at a time, holding the
	// connection until the rows are closed.
	stream(stmt string, args []Value) !Rows
	// query_sets runs a statement that may return several result sets,
	// such as a call of a MySQL procedure, and returns each of them.
	query_sets(stmt string, args []Value) ![]RowSet
	// prepare readies a statement to run many times with other values.
	prepare(stmt string) !Statement
	// interrupt asks the statement that runs now to stop, which fails it.
	// Another thread calls it, so it must be safe to call at any time.
	interrupt()
	// alive reports whether an idle connection can still be used: false
	// when the server has closed it.
	alive() bool
	close()
}

// Rows are a query's rows, read one at a time: see Conn.stream.
pub interface Rows {
mut:
	columns() []string
	// next reads the next row, which row then returns. It returns false
	// when no row is left.
	next() !bool
	row() Row
	// close ends the rows before the last one, and frees the connection.
	close()
}

// Statement is a statement prepared once and run many times: see
// Conn.prepare.
pub interface Statement {
mut:
	query(args []Value) !RowSet
	exec(args []Value) !Result
	stream(args []Value) !Rows
	close()
}

// Options are what a driver needs to open a connection.
pub struct Options {
pub:
	url       string // the whole connection string, such as postgres://user@host/name
	scheme    string // the URL's scheme: sqlite, postgres, mysql or mariadb
	base_path string // the application's directory, for relative SQLite paths
}

// Driver connects Laravel to one kind of database. Each driver is a module
// of its own, so an application compiles only the drivers it lists:
// `drivers: [sqlite.driver]`.
pub struct Driver {
pub:
	name    string
	schemes []string
	// dialect returns the SQL dialect for a URL scheme the driver handles.
	dialect fn (scheme string) Dialect = unsafe { nil }
	open    fn (options Options) !Conn = unsafe { nil }
	// single reports whether a URL names a database that only one
	// connection can see, such as SQLite in memory.
	single fn (options Options) bool = unsafe { nil }
}

// Failure is the kind of error a database reported, the same on every
// database.
pub enum Failure {
	other
	unique_violation
	foreign_key_violation
	check_violation
	not_null_violation
	deadlock
	lock_timeout
	connection_failure
	missing_database
	lost_connection
	invalid_value
}

// DriverError is what a driver returns for a failed statement.
pub struct DriverError {
	Error
pub:
	message string
	failure Failure
	code    string // the database's own error code, such as a SQLSTATE
}

pub fn (e DriverError) msg() string {
	return e.message
}

// trace_summary describes the failure by the database's code, never its
// message, which may quote a value.
pub fn (e DriverError) trace_summary() tracing.TraceSummary {
	return code_summary(e.code)
}
