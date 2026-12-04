module db

import time

// Null is SQL NULL. Values are typed so NULL, '' and 0 stay distinct.
pub struct Null {}

pub type Value = Null | []u8 | bool | f64 | i64 | string | time.Time

pub fn (v Value) is_null() bool {
	return v is Null
}

pub fn (v Value) to_i64() i64 {
	return match v {
		i64 { v }
		f64 { i64(v) }
		bool { if v { i64(1) } else { i64(0) } }
		string { v.i64() }
		else { 0 }
	}
}

pub fn (v Value) to_f64() f64 {
	return match v {
		f64 { v }
		i64 { f64(v) }
		string { v.f64() }
		else { 0.0 }
	}
}

pub fn (v Value) to_str() string {
	return match v {
		string { v }
		i64 { v.str() }
		f64 { v.str() }
		bool { if v { '1' } else { '0' } }
		[]u8 { v.bytestr() }
		time.Time { v.format_ss() }
		Null { '' }
	}
}

pub fn (v Value) to_bool() bool {
	return match v {
		bool { v }
		i64 { v != 0 }
		string { v in ['1', 'true'] }
		else { false }
	}
}

pub fn (v Value) to_time() !time.Time {
	return match v {
		time.Time { v }
		string { time.parse(v)! }
		else { error('cannot read ${v.type_name()} as a time') }
	}
}

pub struct Row {
pub:
	columns []string
	values  []Value
}

pub fn (r Row) get(column string) Value {
	for i, c in r.columns {
		if c == column {
			return r.values[i]
		}
	}
	return Null{}
}

pub struct ExecResult {
pub:
	rows_affected i64
	last_id       i64
}

// Driver is what each database (SQLite, PostgreSQL, MySQL) implements.
pub interface Driver {
	dialect() Dialect
mut:
	query(stmt_sql string, args []Value) ![]Row
	exec(stmt_sql string, args []Value) !ExecResult
}

pub enum Dialect {
	sqlite
	postgres
	mysql
}

// NotFoundError is returned by first/find when no row matches; web.fail maps it to 404.
pub struct NotFoundError {
	Error
pub:
	model string
	key   string
}

pub fn (e NotFoundError) msg() string {
	return 'No query results for model `${e.model}` with the key `${e.key}`.'
}

pub fn (e NotFoundError) code() int {
	return 404
}
