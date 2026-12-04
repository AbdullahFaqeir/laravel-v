module db

import json2
import strings
import time

// A column's name may reach inside a JSON document: options->language,
// or options->languages[0]. JsonPath is the column and the steps into it.
struct JsonStep {
	key   string // '' for an array index
	index int
}

struct JsonPath {
	column string
	steps  []JsonStep
}

// JsonWrite is a value to write at a path of a JSON column.
struct JsonWrite {
	steps []JsonStep
	value Value
}

fn valid_key(key string) bool {
	return key != '' && key.bytes().all(it.is_letter() || it.is_digit() || it == `_` || it == `-`)
}

// parse_column reads a column's name and its JSON path, if it has one.
fn parse_column(name string) !JsonPath {
	parts := name.split('->')
	mut steps := []JsonStep{}
	for part in parts[1..] {
		trimmed := part.trim_space()
		key := trimmed.all_before('[')
		mut rest := if trimmed.contains('[') { trimmed.all_after_first('[') } else { '' }
		if !valid_key(key) {
			return error('db: the JSON path ${name} has the key "${key}": a key may hold only letters, digits, _, and -')
		}
		steps << JsonStep{
			key: key
		}
		for rest != '' {
			if !rest.contains(']') {
				return error("db: the JSON path ${name} has an array index that isn't a number in brackets, such as [0]")
			}
			digits := rest.all_before(']')
			after := rest.all_after_first(']')
			if digits == '' || !digits.bytes().all(it.is_digit()) || (after != '' && after[0] != `[`) {
				return error("db: the JSON path ${name} has an array index that isn't a number in brackets, such as [0]")
			}
			steps << JsonStep{
				index: digits.int()
			}
			rest = after.trim_string_left('[')
		}
	}
	return JsonPath{
		column: parts[0].trim_space()
		steps:  steps
	}
}

// arrows writes a path with PostgreSQL's operators. The last step reads
// text when text is set, and a document otherwise.
fn arrows(steps []JsonStep, text bool) string {
	mut out := strings.new_builder(32)
	for i, step in steps {
		out.write_string('->')
		if text && i == steps.len - 1 {
			out.write_string('>')
		}
		if step.key == '' {
			out.write_string(step.index.str())
		} else {
			out.write_string("'${step.key}'")
		}
	}
	return out.str()
}

// path_literal writes a path as SQLite and MySQL read one: '$."a"[0]'.
fn path_literal(steps []JsonStep) string {
	mut out := strings.new_builder(32)
	out.write_string("'$")
	for step in steps {
		if step.key == '' {
			out.write_string('[${step.index}]')
		} else {
			out.write_string('."${step.key}"')
		}
	}
	out.write_string("'")
	return out.str()
}

// text reads the value at the path as text.
fn (p JsonPath) text(dialect Dialect) string {
	if p.steps.len == 0 {
		return quote(dialect, p.column)
	}
	if dialect == .postgres {
		return quote(dialect, p.column) + arrows(p.steps, true)
	}
	value := 'json_extract(${quote(dialect, p.column)}, ${path_literal(p.steps)})'
	if dialect == .sqlite {
		return value
	}
	return "(case when json_type(${value}) = json_type('null') then null else json_unquote(${value}) end)"
}

// jsonb reads the value at the path as a PostgreSQL document.
fn (p JsonPath) jsonb(dialect Dialect) string {
	return '(${quote(dialect, p.column)}::jsonb${arrows(p.steps, false)})'
}

// document names the document at the path, as the JSON functions of each
// database take it.
fn (p JsonPath) document(dialect Dialect) string {
	if dialect == .postgres {
		return p.jsonb(dialect)
	}
	if p.steps.len == 0 {
		return quote(dialect, p.column)
	}
	return '${quote(dialect, p.column)}, ${path_literal(p.steps)}'
}

// column_sql writes a column, which may have a JSON path and an alias.
fn column_sql(dialect Dialect, name string) !string {
	if !name.contains('->') {
		return quote(dialect, name)
	}
	lower := name.to_lower()
	if at := lower.last_index(' as ') {
		return column_sql(dialect, name[..at])! + ' as ' + quote_part(dialect, name[at + 4..].trim_space())
	}
	return parse_column(name)!.text(dialect)
}

// ordered_sql writes a column to sort by. A JSON value sorts by its own
// type on PostgreSQL and MySQL, so numbers sort as numbers.
fn ordered_sql(dialect Dialect, column string) !string {
	if !column.contains('->') || dialect !in [.postgres, .mysql] {
		return column_sql(dialect, column)
	}
	path := parse_column(column)!
	if dialect == .mysql {
		return 'json_extract(${path.document(dialect)})'
	}
	return path.jsonb(dialect)
}

fn json_scalar(value Value) bool {
	return match value {
		bool, int, i64, u64, f64 { true }
		else { false }
	}
}

// json_encode writes a value as JSON: NULL, a boolean, a number, text, a
// time, a list of those, or a document made with db.json.
pub fn json_encode(value Value) !string {
	match value {
		Null {
			return 'null'
		}
		bool {
			return if value { 'true' } else { 'false' }
		}
		int, i64, u64, f64 {
			return value.str()
		}
		string {
			return quoted_json(value)
		}
		time.Time {
			return quoted_json(json_time(value))
		}
		Json {
			return value.text
		}
		List {
			mut items := []string{cap: value.items.len}
			for item in value.items {
				items << json_encode(item)!
			}
			return '[' + items.join(',') + ']'
		}
		else {
			return error("db: a ${value.type_name()} can't be written as JSON")
		}
	}
}

// quoted_json writes text as a JSON string.
fn quoted_json(text string) string {
	return json2.encode[string](text)
}

// json_time writes a time as JSON holds one: 2026-12-04T10:30:00.25Z.
fn json_time(t time.Time) string {
	return format_time(t).replace_once(' ', 'T') + 'Z'
}

// compared writes the column on the left of a comparison, and returns the
// values as that side compares them. PostgreSQL compares a JSON number or
// boolean as a document, so 3 doesn't match "3"; MySQL reads a JSON
// boolean as the text true or false.
fn compared(dialect Dialect, column string, values []Value) !(string, []Value) {
	if !column.contains('->') {
		return quote(dialect, column), values
	}
	path := parse_column(column)!
	match dialect {
		.postgres {
			if !values.all(json_scalar(it)) {
				return path.text(dialect), values
			}
			mut encoded := []Value{cap: values.len}
			for value in values {
				encoded << Value(json_encode(value)!)
			}
			return path.jsonb(dialect), encoded
		}
		.mysql, .mariadb {
			mut bound := []Value{cap: values.len}
			for value in values {
				bound << if value is bool {
					Value(if value { 'true' } else { 'false' })
				} else {
					value
				}
			}
			return path.text(dialect), bound
		}
		.sqlite {
			return path.text(dialect), values
		}
	}
}

// json_value writes a value to store in a JSON document.
fn json_value(value Value, placeholder string, before string, after string) !Expr {
	if value is Raw {
		return Expr{
			sql:  before + value.expr + after
			args: value.args
		}
	}
	return Expr{
		sql:  placeholder
		args: [Value(json_encode(value)!)]
	}
}

// json_assignment writes `column = ...` for values set at paths of one
// JSON column, leaving the rest of the document as it is.
fn json_assignment(dialect Dialect, column string, writes []JsonWrite) !Expr {
	mut args := []Value{}
	mut out := strings.new_builder(64)
	if dialect == .postgres {
		out.write_string('jsonb_set('.repeat(writes.len) + quote(dialect, column) + '::jsonb')
		for w in writes {
			out.write_string(", '{")
			for i, step in w.steps {
				if i > 0 {
					out.write_string(',')
				}
				out.write_string(if step.key == '' { step.index.str() } else { '"${step.key}"' })
			}
			out.write_string("}', ")
			value := json_value(w.value, '?', 'to_jsonb(', ')')!
			out.write_string(value.sql + ')')
			args << value.args
		}
	} else {
		out.write_string('json_set(' + quote(dialect, column))
		mark := if dialect == .sqlite { 'json(?)' } else { "json_extract(?, '$')" }
		for w in writes {
			out.write_string(', ${path_literal(w.steps)}, ')
			value := json_value(w.value, mark, '', '')!
			out.write_string(value.sql)
			args << value.args
		}
		out.write_string(')')
	}
	return Expr{
		sql:  '${quote(dialect, column)} = ${out.str()}'
		args: args
	}
}

// where_json_contains keeps rows whose JSON document holds a value: an
// array that has every element given, or an object that has every pair.
//
//	q.where_json_contains('options->languages', 'en')
//	q.where_json_contains('options->languages', db.json(['en', 'de']))
//
// SQLite checks the elements of an array, and can't look for an object.
pub fn (q Query) where_json_contains(column string, value Value) Query {
	return q.json_contains(column, value, false)
}

// where_json_doesnt_contain keeps rows whose JSON document lacks a value.
pub fn (q Query) where_json_doesnt_contain(column string, value Value) Query {
	return q.json_contains(column, value, true)
}

fn (q &Query) json_contains(column string, value Value, negated bool) Query {
	path := parse_column(column) or { return q.fail(err.msg()) }
	encoded := json_encode(value) or {
		return q.fail("db: the value a JSON document should contain can't be JSON: ${err.msg()}")
	}
	decoded := json2.decode[json2.Any](encoded) or {
		return q.fail("db: the value a JSON document should contain can't be JSON: ${err.msg()}")
	}
	return q.custom('and', fn [column, path, encoded, decoded, negated] (dialect Dialect) !Expr {
		not := if negated { 'not ' } else { '' }
		if dialect == .postgres {
			return Expr{
				sql:  '${not}coalesce(${path.jsonb(dialect)} @> ?, false)'
				args: [Value(encoded)]
			}
		}
		if dialect in [.mysql, .mariadb] {
			mut document := quote(dialect, path.column)
			if path.steps.len > 0 {
				document = 'json_extract(${path.document(dialect)})'
			}
			return Expr{
				sql:  '${not}coalesce(json_contains(${document}, ?), 0)'
				args: [Value(encoded)]
			}
		}
		elements := if decoded is []json2.Any { decoded } else { [decoded] }
		mut conditions := []string{}
		mut args := []Value{}
		for element in elements {
			if element is map[string]json2.Any {
				return error("db: SQLite can't check that a JSON document at ${column} contains an object: compare its keys with where instead")
			}
			conditions << 'exists (select 1 from json_each(${path.document(dialect)}) where "json_each"."value" is ?)'
			args << each_value(element)
		}
		if conditions.len == 0 {
			conditions << "json_type(${path.document(dialect)}) is 'array'"
		}
		return Expr{
			sql:  '${not}(${conditions.join(' and ')})'
			args: args
		}
	})
}

// each_value is what SQLite's json_each reads for an element: its value,
// or the text of an array.
fn each_value(element json2.Any) Value {
	match element {
		string { return Value(element) }
		bool { return Value(element) }
		f64 { return Value(element) }
		i64 { return Value(element) }
		json2.Null { return Value(Null{}) }
		else { return Value(element.json_str()) }
	}
}

// where_json_contains_key keeps rows whose JSON document has the key, or
// the array index, at the end of the path:
// q.where_json_contains_key('options->theme').
pub fn (q Query) where_json_contains_key(column string) Query {
	return q.json_contains_key(column, false)
}

// where_json_doesnt_contain_key keeps rows whose JSON document lacks the
// key at the end of the path.
pub fn (q Query) where_json_doesnt_contain_key(column string) Query {
	return q.json_contains_key(column, true)
}

fn (q &Query) json_contains_key(column string, negated bool) Query {
	path := parse_column(column) or { return q.fail(err.msg()) }
	if path.steps.len == 0 {
		return q.fail('db: where_json_contains_key needs a column with a JSON path, such as options->theme, but it was given ${column}')
	}
	return q.custom('and', fn [path, negated] (dialect Dialect) !Expr {
		not := if negated { 'not ' } else { '' }
		if dialect == .postgres {
			last := path.steps[path.steps.len - 1]
			parent := JsonPath{
				column: path.column
				steps:  path.steps[..path.steps.len - 1]
			}.jsonb(dialect)
			if last.key == '' {
				return Expr{
					sql: "${not}(case when jsonb_typeof(${parent}) = 'array' then jsonb_array_length(${parent}) > ${last.index} else false end)"
				}
			}
			return Expr{
				sql: "${not}(case when jsonb_typeof(${parent}) = 'object' then jsonb_exists(${parent}, '${last.key}') else false end)"
			}
		}
		if dialect in [.mysql, .mariadb] {
			return Expr{
				sql: "${not}coalesce(json_contains_path(${quote(dialect, path.column)}, 'one', ${path_literal(path.steps)}), 0)"
			}
		}
		return Expr{
			sql: '${not}(json_type(${path.document(dialect)}) is not null)'
		}
	})
}

// where_json_length compares the number of elements of a JSON array, or
// of keys of an object, with a number:
// q.where_json_length('options->languages', '>', 1).
pub fn (q Query) where_json_length(column string, op string, length int) Query {
	checked := operator(op) or { return q.fail(err.msg()) }
	path := parse_column(column) or { return q.fail(err.msg()) }
	return q.custom('and', fn [path, checked, length] (dialect Dialect) !Expr {
		function := match dialect {
			.postgres { 'jsonb_array_length' }
			.sqlite { 'json_array_length' }
			.mysql, .mariadb { 'json_length' }
		}
		return Expr{
			sql:  '${function}(${path.document(dialect)}) ${checked} ?'
			args: [Value(length)]
		}
	})
}
