module db

import time
import laravel.crypt
import laravel.meta

// seal_plain returns values with the plain value of each column that a
// crypt.Encrypted field of T fills, such as a string for a
// crypt.Encrypted[string], made a crypt.Encrypted of the field's type so
// that the write encrypts it, as the Go port's models do. A value that is
// already encrypted, NULL or raw SQL stays as it is. name names T in an
// error.
//
// db.Value holds only plain scalars, so a crypt.Encrypted of a list or a
// struct is written with db.value_of(crypt.new_encrypted(v)).
pub fn seal_plain[T](values Values, name string) !Values {
	holder := []T{len: 1}
	mut out := values.clone()
	seal_fields(holder[0], '', values, name, mut out)!
	return out
}

fn seal_fields[T](m T, prefix string, values Values, name string, mut out Values) ! {
	$for field in T.fields {
		if !meta.has(field.attrs, 'Skip') && !is_relation(field.attrs)
			&& !meta.has(field.attrs, 'JsonColumn') {
			column := prefix + column_name(field.attrs, field.name)
			$if field.is_embed {
				seal_fields(m.$(field.name), prefix, values, name, mut out)!
			} $else $if field.typ is crypt.Sealer {
				if value := values[column] {
					if needs_sealing(value) {
						sealed := seal_as(m.$(field.name), value) or {
							return error("model: ${name}'s ${column} column is encrypted, and the value can't fill it: ${err.msg()}")
						}
						out[column] = sealed
					}
				}
			} $else $if field.typ is $option {
				if value := values[column] {
					if needs_sealing(value) {
						sealed, encrypted := seal_optional(m.$(field.name), value) or {
							return error("model: ${name}'s ${column} column is encrypted, and the value can't fill it: ${err.msg()}")
						}
						if encrypted {
							out[column] = sealed
						}
					}
				}
			}
		}
	}
}

// needs_sealing reports whether a value written to an encrypted column is
// a plain value: not NULL, raw SQL or one already encrypted.
fn needs_sealing(value Value) bool {
	return match value {
		Null, Sealed, Raw, Omitted { false }
		else { true }
	}
}

fn seal_optional[E](_ ?E, value Value) !(Value, bool) {
	$if E is crypt.Sealer {
		holder := []E{len: 1}
		return seal_as(holder[0], value)!, true
	}
	return value, false
}

// seal_as makes a crypt.Encrypted of the field's type hold a plain value,
// and returns it to be written encrypted.
fn seal_as[E](_ E, value Value) !Value {
	mut holder := []E{len: 1}
	mut e := holder[0]
	mut filled := false
	$for f in E.fields {
		if f.name == 'value' {
			e.$(f.name) = plain_as(e.$(f.name), value)!
			filled = true
		}
	}
	if !filled {
		return error('a ${typeof[E]().name} has no value field to fill')
	}
	return value_of(e)
}

// plain_as converts a plain value to the type X, as the Go port's models
// assign one: a value of the type, or a number or text that converts.
fn plain_as[X](_ X, value Value) !X {
	$if X is string {
		if value is string {
			return value
		}
	} $else $if X is bool {
		if value is bool {
			return value
		}
	} $else $if X is time.Time {
		if value is time.Time {
			return value
		}
	} $else $if X is $int {
		match value {
			i64 { return X(value) }
			int { return X(value) }
			u64 { return X(value) }
			f64 { return X(value) }
			else {}
		}
	} $else $if X is $float {
		match value {
			i64 { return X(value) }
			int { return X(value) }
			u64 { return X(value) }
			f64 { return X(value) }
			else {}
		}
	}
	return error("a ${value.type_name()} isn't a ${typeof[X]().name}")
}
