module db

import laravel.tracing

// QueryError is a query that failed. Its message has the database's error
// and the SQL, but not the bound values, so passwords and tokens stay out
// of your log.
pub struct QueryError {
	Error
pub:
	message string
	stmt    string
	failure Failure
	code    string
}

pub fn (e QueryError) msg() string {
	return if e.stmt != '' { 'db: ${e.message} (SQL: ${e.stmt})' } else { 'db: ${e.message}' }
}

// NotFoundError is a query for one row that matched none. Passed to
// web.fail, it answers with a 404.
pub struct NotFoundError {
	Error
pub:
	table string
	key   string
}

pub fn (e NotFoundError) msg() string {
	if e.key != '' {
		return 'No query results for `${e.table}` with the key `${e.key}`.'
	}
	return if e.table != '' { 'No query results for `${e.table}`.' } else { 'No query results.' }
}

pub fn (e NotFoundError) code() int {
	return 404
}

// MultipleRowsError is a query for the only matching row that matched several.
pub struct MultipleRowsError {
	Error
pub:
	table string
}

pub fn (e MultipleRowsError) msg() string {
	return 'db: more than one row in ${e.table} matched a query that expected one'
}

// is_not_found reports whether an error is a missing row.
pub fn is_not_found(err IError) bool {
	return err is NotFoundError
}

// failure_of returns the kind of failure a database reported, the same on
// every database.
pub fn failure_of(err IError) Failure {
	if err is QueryError {
		return err.failure
	}
	if err is DriverError {
		return err.failure
	}
	return .other
}

// is_unique_violation reports whether a write broke a unique index or a
// primary key, such as a second account with the same email address.
pub fn is_unique_violation(err IError) bool {
	return failure_of(err) == .unique_violation
}

fn wrap(err IError, stmt string) IError {
	if err is DriverError {
		return QueryError{
			message: err.message
			stmt:    stmt
			failure: err.failure
			code:    err.code
		}
	}
	if err is QueryError {
		return err
	}
	return QueryError{
		message: err.msg()
		stmt:    stmt
	}
}

// trace_summary describes the failure by the database's code, never its
// message, which may quote a value.
pub fn (e QueryError) trace_summary() tracing.TraceSummary {
	return code_summary(e.code)
}

fn code_summary(code string) tracing.TraceSummary {
	if code == '' {
		return tracing.TraceSummary{'_OTHER', 'database error'}
	}
	return tracing.TraceSummary{code, 'database error ' + code}
}
