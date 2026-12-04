module db

import time

// Row is one row of a result: its columns' names and values, in order.
pub struct Row {
pub:
	columns []string
	values  []Value
}

// get returns a column's value, or none when the row has no such column.
pub fn (r Row) get(column string) ?Value {
	for i, c in r.columns {
		if c == column {
			return r.values[i]
		}
	}
	return none
}

// Column names the column a field reads, when it isn't the field's name:
// `email string @[db.Column(name: 'email_address')]`.
@[attribute]
pub struct Column {
pub:
	name string
}

// Skip marks a field that isn't a column: `unread int @[db.Skip]`.
@[attribute]
pub struct Skip {}

fn mismatch(column string, v Value, want string) IError {
	if v is Null {
		return error('db: the column ${column} is NULL, which a ${want} field can\'t hold; make the field optional (?${want})')
	}
	return error('db: the column ${column} holds a ${v.type_name()}, which a ${want} field can\'t hold')
}

fn to_i64(column string, v Value, want string) !i64 {
	match v {
		i64 {
			return v
		}
		int {
			return i64(v)
		}
		bool {
			return if v { i64(1) } else { i64(0) }
		}
		f64 {
			if v == f64(i64(v)) {
				return i64(v)
			}
		}
		string {
			t := v.trim_space()
			digits := if t.starts_with('-') { t[1..] } else { t }
			if digits != '' && digits.bytes().all(it.is_digit()) {
				return t.i64()
			}
		}
		u64 {
			return i64(v)
		}
		else {}
	}
	return mismatch(column, v, want)
}

fn to_f64(column string, v Value) !f64 {
	match v {
		f64 { return v }
		i64 { return f64(v) }
		int { return f64(v) }
		string { return v.f64() }
		else {}
	}
	return mismatch(column, v, 'f64')
}

fn to_bool(column string, v Value) !bool {
	match v {
		bool { return v }
		i64 { return v != 0 }
		int { return v != 0 }
		string { return v in ['1', 't', 'true', 'TRUE', 'True'] }
		else {}
	}
	return mismatch(column, v, 'bool')
}

fn to_string(column string, v Value) !string {
	match v {
		string { return v }
		[]u8 { return v.bytestr() }
		i64 { return v.str() }
		int { return v.str() }
		u64 { return v.str() }
		f64 { return v.str() }
		bool { return if v { '1' } else { '0' } }
		time.Time { return format_time(v) }
		else {}
	}
	return mismatch(column, v, 'string')
}

fn to_bytes(column string, v Value) ![]u8 {
	match v {
		[]u8 { return v }
		string { return v.bytes() }
		else {}
	}
	return mismatch(column, v, '[]u8')
}

fn to_time(column string, v Value) !time.Time {
	match v {
		time.Time { return v }
		string { return parse_time(v)! }
		i64 { return time.unix(v) }
		else {}
	}
	return mismatch(column, v, 'time.Time')
}

// scan sets dest, a field or a variable of any supported type, from a
// value. An optional type holds none for NULL; any other type refuses NULL.
pub fn scan[F](mut dest F, v Value, column string) ! {
	$if F is i64 {
		dest = to_i64(column, v, 'i64')!
	} $else $if F is int {
		dest = int(to_i64(column, v, 'int')!)
	} $else $if F is u64 {
		dest = u64(to_i64(column, v, 'u64')!)
	} $else $if F is u32 {
		dest = u32(to_i64(column, v, 'u32')!)
	} $else $if F is i16 {
		dest = i16(to_i64(column, v, 'i16')!)
	} $else $if F is u8 {
		dest = u8(to_i64(column, v, 'u8')!)
	} $else $if F is f64 {
		dest = to_f64(column, v)!
	} $else $if F is f32 {
		dest = f32(to_f64(column, v)!)
	} $else $if F is bool {
		dest = to_bool(column, v)!
	} $else $if F is string {
		dest = to_string(column, v)!
	} $else $if F is []u8 {
		dest = to_bytes(column, v)!
	} $else $if F is time.Time {
		dest = to_time(column, v)!
	} $else $if F is ?i64 {
		if v is Null {
			dest = ?i64(none)
		} else {
			dest = ?i64(to_i64(column, v, 'i64')!)
		}
	} $else $if F is ?int {
		if v is Null {
			dest = ?int(none)
		} else {
			dest = ?int(int(to_i64(column, v, 'int')!))
		}
	} $else $if F is ?u64 {
		if v is Null {
			dest = ?u64(none)
		} else {
			dest = ?u64(u64(to_i64(column, v, 'u64')!))
		}
	} $else $if F is ?f64 {
		if v is Null {
			dest = ?f64(none)
		} else {
			dest = ?f64(to_f64(column, v)!)
		}
	} $else $if F is ?bool {
		if v is Null {
			dest = ?bool(none)
		} else {
			dest = ?bool(to_bool(column, v)!)
		}
	} $else $if F is ?string {
		if v is Null {
			dest = ?string(none)
		} else {
			dest = ?string(to_string(column, v)!)
		}
	} $else $if F is ?[]u8 {
		if v is Null {
			dest = ?[]u8(none)
		} else {
			dest = ?[]u8(to_bytes(column, v)!)
		}
	} $else $if F is ?time.Time {
		if v is Null {
			dest = ?time.Time(none)
		} else {
			dest = ?time.Time(to_time(column, v)!)
		}
	} $else {
		return error('db: the column ${column} can\'t be read into a ${typeof(dest).name} field; mark the field @[db.Skip] if it isn\'t a column')
	}
}

// fill builds a T from a row, matching each field to the column with its
// name (or its db.Column name). Extra columns are ignored. With strict, a
// field without a column is an error, which catches a misspelled name.
pub fn fill[T](row Row, strict bool) !T {
	mut m := T{}
	$for field in T.fields {
		mut column := field.name
		mut skip := false
		$for a in field.attributes {
			$if a is Column {
				column = a.name
			} $else $if a is Skip {
				skip = true
			}
		}
		if !skip {
			if v := row.get(column) {
				scan(mut m.$(field.name), v, column)!
			} else if strict {
				return error('db: the result has no column ${column} for ${T.name}.${field.name}')
			}
		}
	}
	return m
}

// read builds a T from a row: a struct by column names, or a plain value
// (a string, a number, an optional...) from the row's first column.
pub fn read[T](row Row, strict bool) !T {
	$if T is $struct {
		$if T !is time.Time {
			return fill[T](row, strict)!
		}
	}
	if row.values.len == 0 {
		return error('db: the result has no columns')
	}
	// V can't name an optional type in brackets, so a column that may be
	// NULL is read as a db.Value: check is_null(), or use its or_ methods.
	$if T is Value {
		return row.values[0]
	}
	// An array element gives a zero value of any type to scan into.
	mut holder := []T{len: 1}
	scan(mut holder[0], row.values[0], row.columns[0])!
	return holder[0]
}
