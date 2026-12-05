module rule

import context
import time
import laravel.date as civil
import laravel.db
import laravel.numeric as num
import laravel.validation

// unique fails when table already has a row whose column holds the field's
// value, such as an email address that is already registered:
//
//	rule.field(&f.email, rule.required, rule.email, rule.unique('users', 'email'))
//
// The query runs on the database connection of the validation context,
// which r.validate sets to the request. Comparisons follow the column's
// collation, so a case-insensitive MySQL column takes Taylor@example.com
// and taylor@example.com as equal, while PostgreSQL compares text exactly.
//
// unique looks before the handler writes, so two requests with the same
// value at once can both pass. Back the column with a unique index and
// turn its violation into a message with db.is_unique_violation.
pub fn unique(table string, column string) UniqueRule {
	return UniqueRule{
		lookup: Lookup{
			table:  table
			column: column
		}
	}
}

// UniqueRule is the rule unique returns.
pub struct UniqueRule {
	lookup Lookup
	ignore ?db.Value
}

// ignore leaves out the row whose id is id, such as letting a user save
// their profile without changing their own email address:
//
//	rule.unique('users', 'email').ignore(user.id)
pub fn (u UniqueRule) ignore(id db.Value) UniqueRule {
	if id is db.Null {
		return UniqueRule{
			...u
			ignore: none
		}
	}
	return UniqueRule{
		...u
		ignore: id
	}
}

// ignore_case compares text without regard to case, as lower(column) =
// lower(value) on PostgreSQL, MySQL and SQLite.
pub fn (u UniqueRule) ignore_case() UniqueRule {
	return UniqueRule{
		...u
		lookup: Lookup{
			...u.lookup
			ignore_case: true
		}
	}
}

// where keeps the check to rows whose column equals value, or is NULL for
// db.null:
//
//	rule.unique('members', 'email').where('team_id', team_id)
pub fn (u UniqueRule) where(column string, value db.Value) UniqueRule {
	return UniqueRule{
		...u
		lookup: u.lookup.where(column, value)
	}
}

// where_group keeps the check to rows that the conditions a function adds
// match, for what where can't say. The conditions sit in parentheses, so
// an or_where stays inside them.
pub fn (u UniqueRule) where_group(filter fn (db.Query) db.Query) UniqueRule {
	return UniqueRule{
		...u
		lookup: u.lookup.where_group(filter)
	}
}

// message returns a copy that reports text when the check fails.
pub fn (u UniqueRule) message(text string) UniqueRule {
	return UniqueRule{
		...u
		lookup: Lookup{
			...u.lookup
			text: text
		}
	}
}

// validate asks the database and fails when a matching row exists.
pub fn (u UniqueRule) validate(ctx context.Context, f validation.Field) ! {
	mut l := u.lookup
	if id := u.ignore {
		l = l.where_group(fn [id] (q db.Query) db.Query {
			return q.where('id', '<>', id)
		})
	}
	l.check(ctx, f, 'unique', true)!
}

// exists needs table to have a row whose column holds the field's value,
// such as checking that a chosen team exists:
//
//	rule.field(&f.team_id, rule.required, rule.exists('teams', 'id'))
//
// Inside each, exists runs one query per item: pair it with max to bound
// the list and bail to stop at the first failure.
pub fn exists(table string, column string) ExistsRule {
	return ExistsRule{
		lookup: Lookup{
			table:  table
			column: column
		}
	}
}

// ExistsRule is the rule exists returns.
pub struct ExistsRule {
	lookup Lookup
}

// where keeps the check to rows whose column equals value, or is NULL for
// db.null:
//
//	rule.exists('categories', 'id').where('archived_at', db.null)
pub fn (e ExistsRule) where(column string, value db.Value) ExistsRule {
	return ExistsRule{
		lookup: e.lookup.where(column, value)
	}
}

// where_group keeps the check to rows that the conditions a function adds
// match. The conditions sit in parentheses.
pub fn (e ExistsRule) where_group(filter fn (db.Query) db.Query) ExistsRule {
	return ExistsRule{
		lookup: e.lookup.where_group(filter)
	}
}

// message returns a copy that reports text when the check fails.
pub fn (e ExistsRule) message(text string) ExistsRule {
	return ExistsRule{
		lookup: Lookup{
			...e.lookup
			text: text
		}
	}
}

// validate asks the database and fails when no matching row exists.
pub fn (e ExistsRule) validate(ctx context.Context, f validation.Field) ! {
	e.lookup.check(ctx, f, 'exists', false)!
}

// Lookup is the query unique and exists share.
struct Lookup {
	table       string
	column      string
	text        string
	ignore_case bool
	filters     []fn (db.Query) db.Query
}

fn (l Lookup) where(column string, value db.Value) Lookup {
	return l.where_group(fn [column, value] (q db.Query) db.Query {
		if value is db.Null {
			return q.where_null(column)
		}
		return q.where(column, '=', value)
	})
}

fn (l Lookup) where_group(filter fn (db.Query) db.Query) Lookup {
	mut filters := l.filters.clone()
	filters << filter
	return Lookup{
		...l
		filters: filters
	}
}

// check fails the field with rule when a row whose column holds the
// field's value exists, or doesn't, as fail_if_found says. A list, an
// object or an upload has no value to compare with a column, so it always
// fails.
fn (l Lookup) check(ctx context.Context, f validation.Field, rule string, fail_if_found bool) ! {
	value := query_value(f) or {
		return validation.Failure{
			rule:    rule
			message: l.text
		}
	}
	mut q := if l.ignore_case {
		db.table(l.table).where_lower(l.column, value)
	} else {
		db.table(l.table).where(l.column, '=', value)
	}
	for filter in l.filters {
		q = q.where_group(filter)
	}
	found := q.exists(ctx)!
	if found != fail_if_found {
		return
	}
	return validation.Failure{
		rule:    rule
		message: l.text
	}
}

// query_value returns the field's value as the database takes it: a bound
// value of a scalar type, or a scalar a Value field holds. Lists, objects,
// uploads, unsigned numbers past i64 and NaN or infinite floats have none.
// The model package's unique and exists use it too.
pub fn query_value(f validation.Field) ?db.Value {
	if bound := f.bound() {
		return scalar_query_value(bound)
	}
	t := f.shape()
	if !isnil(t) && t.kind != .dynamic && t.kind != .iface {
		return none
	}
	return scalar_query_value(f.value)
}

fn scalar_query_value(v validation.Value) ?db.Value {
	match v {
		string {
			return db.Value(v)
		}
		bool {
			return db.Value(v)
		}
		i64 {
			return db.Value(v)
		}
		u64 {
			if v > u64(max_i64) {
				return none
			}
			return db.Value(v)
		}
		f64 {
			if !is_finite(v) {
				return none
			}
			return db.Value(v)
		}
		f32 {
			if !is_finite(f64(v)) {
				return none
			}
			return db.Value(f64(v))
		}
		time.Time {
			return db.Value(v)
		}
		civil.Date {
			return db.Value(v.str())
		}
		num.Decimal {
			return db.Value(v.str())
		}
		validation.Enum {
			// V stores an enum as its number.
			return db.Value(v.number)
		}
		else {
			return none
		}
	}
}
