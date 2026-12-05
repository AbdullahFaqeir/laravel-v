module model

import context
import laravel.db
import laravel.validation
import laravel.validation.rule

// unique returns a rule that fails when T's table already has a row whose
// column holds the field's value, such as an email address that is
// already registered:
//
//	rule.field(&f.email, rule.required, rule.email, model.unique[User]())
//
// unique checks the column of T named like the field it validates (email
// for an email field). unique_on names the column, for a form field named
// otherwise.
//
// The query runs on the database of the validation context, which
// r.validate sets to the request. Comparisons follow the column's
// collation, so a case-insensitive MySQL column takes Taylor@example.com
// and taylor@example.com as equal, while PostgreSQL compares text exactly.
//
// unique panics when T is a type that holds a model with its join row or
// has no id column, and its validate panics when T has no column named
// like the field.
//
// unique looks before the handler writes, so two requests with the same
// value at once can both pass. Back the column with a unique index and
// turn its violation into a message with db.is_unique_violation.
pub fn unique[T]() UniqueRule[T] {
	return UniqueRule[T]{
		lookup: RuleLookup[T]{
			column: rule_column[T]('unique', '') or { panic(err.msg()) }
		}
	}
}

// unique_on is unique on a column you name, for a form field named
// otherwise:
//
//	rule.field(&f.new_email, rule.required, rule.email, model.unique_on[User]('email'))
//
// It panics when T has no such column. (The Go port takes the column as
// an optional argument of Unique.)
pub fn unique_on[T](column string) UniqueRule[T] {
	return UniqueRule[T]{
		lookup: RuleLookup[T]{
			column: rule_column[T]('unique', column) or { panic(err.msg()) }
		}
	}
}

// UniqueRule is the rule unique returns.
pub struct UniqueRule[T] {
	lookup RuleLookup[T]
	ignore ?db.Value
}

// ignore leaves a model's own row out of the check, such as letting a
// user save their profile without changing their own email address:
//
//	model.unique[User]().ignore(user)
pub fn (u UniqueRule[T]) ignore(m T) UniqueRule[T] {
	return u.ignore_key(key_of(m))
}

// ignore_key leaves out the row whose id is key. db.null leaves out none.
pub fn (u UniqueRule[T]) ignore_key(key db.Value) UniqueRule[T] {
	if key is db.Null {
		return UniqueRule[T]{
			...u
			ignore: none
		}
	}
	return UniqueRule[T]{
		...u
		ignore: key
	}
}

// ignore_case compares text without regard to case, as lower(column) =
// lower(value) on PostgreSQL, MySQL and SQLite.
pub fn (u UniqueRule[T]) ignore_case() UniqueRule[T] {
	return UniqueRule[T]{
		...u
		lookup: RuleLookup[T]{
			...u.lookup
			ignore_case: true
		}
	}
}

// where keeps the check to rows whose column equals value, or is NULL for
// db.null:
//
//	model.unique[Member]().where('team_id', team_id)
//
// where panics when T has no such column.
pub fn (u UniqueRule[T]) where(column string, value db.Value) UniqueRule[T] {
	return UniqueRule[T]{
		...u
		lookup: u.lookup.where(column, value) or { panic(err.msg()) }
	}
}

// where_group keeps the check to rows that the conditions a function adds
// match, for what where can't say:
//
//	model.unique[Member]().where_group(fn (q model.Builder[Member]) model.Builder[Member] {
//		return q.where('role', '<>', 'guest').or_where_null('left_at')
//	})
//
// The conditions sit in parentheses, so an or_where stays inside them.
pub fn (u UniqueRule[T]) where_group(filter fn (Builder[T]) Builder[T]) UniqueRule[T] {
	return UniqueRule[T]{
		...u
		lookup: u.lookup.where_group(filter)
	}
}

// message returns a copy that reports text when the check fails.
pub fn (u UniqueRule[T]) message(text string) UniqueRule[T] {
	return UniqueRule[T]{
		...u
		lookup: RuleLookup[T]{
			...u.lookup
			text: text
		}
	}
}

// validate asks the database and fails when a matching row exists.
pub fn (u UniqueRule[T]) validate(ctx context.Context, f validation.Field) ! {
	mut l := u.lookup
	if key := u.ignore {
		l = l.where_group(fn [key] [T](q Builder[T]) Builder[T] {
			return q.where(key_column, '<>', key)
		})
	}
	l.check(ctx, f, 'unique', true)!
}

// exists returns a rule that needs T's table to have a row whose column
// holds the field's value, such as checking that a chosen category
// exists:
//
//	rule.field(&f.category_id, rule.required, model.exists[Category]())
//
// exists checks T's id; exists_on checks another of its columns:
//
//	rule.field(&f.category_slug, rule.required, model.exists_on[Category]('slug'))
//
// Inside rule.each, exists runs one query per item: pair it with max to
// bound the list and bail to stop at the first failure.
//
// exists panics when T is a type that holds a model with its join row or
// has no id column.
pub fn exists[T]() ExistsRule[T] {
	return exists_on[T](key_column)
}

// exists_on is exists on a column you name. It panics when T has no such
// column.
pub fn exists_on[T](column string) ExistsRule[T] {
	return ExistsRule[T]{
		lookup: RuleLookup[T]{
			column: rule_column[T]('exists', column) or { panic(err.msg()) }
		}
	}
}

// ExistsRule is the rule exists returns.
pub struct ExistsRule[T] {
	lookup RuleLookup[T]
}

// where keeps the check to rows whose column equals value, or is NULL for
// db.null:
//
//	model.exists[Category]().where('archived_at', db.null)
//
// where panics when T has no such column.
pub fn (e ExistsRule[T]) where(column string, value db.Value) ExistsRule[T] {
	return ExistsRule[T]{
		lookup: e.lookup.where(column, value) or { panic(err.msg()) }
	}
}

// where_group keeps the check to rows that the conditions a function adds
// match. The conditions sit in parentheses.
pub fn (e ExistsRule[T]) where_group(filter fn (Builder[T]) Builder[T]) ExistsRule[T] {
	return ExistsRule[T]{
		lookup: e.lookup.where_group(filter)
	}
}

// message returns a copy that reports text when the check fails.
pub fn (e ExistsRule[T]) message(text string) ExistsRule[T] {
	return ExistsRule[T]{
		lookup: RuleLookup[T]{
			...e.lookup
			text: text
		}
	}
}

// validate asks the database and fails when no matching row exists.
pub fn (e ExistsRule[T]) validate(ctx context.Context, f validation.Field) ! {
	e.lookup.check(ctx, f, 'exists', false)!
}

// RuleLookup is the model's query that unique and exists share.
struct RuleLookup[T] {
	column      string
	text        string
	ignore_case bool
	filters     []fn (Builder[T]) Builder[T]
}

fn (l RuleLookup[T]) where(column string, value db.Value) !RuleLookup[T] {
	check_column[T](column)!
	return l.where_group(fn [column, value] [T](q Builder[T]) Builder[T] {
		if value is db.Null {
			return q.where_null(column)
		}
		return q.where(column, '=', value)
	})
}

fn (l RuleLookup[T]) where_group(filter fn (Builder[T]) Builder[T]) RuleLookup[T] {
	mut filters := l.filters.clone()
	filters << filter
	return RuleLookup[T]{
		...l
		filters: filters
	}
}

// check fails the field with the rule kind when a row whose column holds the
// field's value exists, or doesn't, as fail_if_found says. A list, an
// object or an upload has no value to compare with a column, so it always
// fails.
fn (l RuleLookup[T]) check(ctx context.Context, f validation.Field, kind string, fail_if_found bool) ! {
	mut column := l.column
	if column == '' {
		column = inferred_rule_column[T](f.path) or { panic(err.msg()) }
	}
	value := rule.query_value(f) or {
		return validation.Failure{
			rule:    kind
			message: l.text
		}
	}
	mut q := query[T]()
	if l.ignore_case {
		checked := column_of[T](column)
		q = q.checked(q.q.where_lower(checked.name, value), [checked])
	} else {
		q = q.where(column, '=', value)
	}
	for filter in l.filters {
		q = q.where_group(filter)
	}
	found := q.exists(ctx)!
	if found != fail_if_found {
		return
	}
	return validation.Failure{
		rule:    kind
		message: l.text
	}
}

// rule_column checks a rule's model and the column it was given, if any.
fn rule_column[T](name string, column string) !string {
	holder := []T{len: 1}
	join_field, _ := join_row_of(holder[0])
	if join_field != '' {
		return error('model: ${name}[${T.name}] needs a model type, not a join-row wrapper')
	}
	if key_column !in columns_of[T]() {
		return error("model: a model's key is its id field, but ${T.name} has no id column")
	}
	if column != '' {
		check_column[T](column)!
	}
	return column
}

// inferred_rule_column is the column named like the last part of a
// field's path, which T must have.
fn inferred_rule_column[T](path string) !string {
	column := path.all_after_last('.')
	columns := columns_of[T]()
	if column !in columns {
		name := name_of[T]()
		return error("model: unique[${name}]() inferred the column \"${column}\" from the field \"${path}\", but ${name} has no such column (its columns are ${columns.join(', ')}; name the column, as in model.unique_on[${name}]('column'))")
	}
	return column
}
