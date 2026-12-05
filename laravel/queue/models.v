module queue

import context
import x.json2
import laravel.db
import laravel.jinja
import laravel.jsontext
import laravel.meta
import laravel.model

// Model marks a job's field that holds a model, an option of one or a
// list of them, as Laravel's SerializesModels and the Go port's
// queue:"model" tag: the queue stores the models' keys, and reads the rows
// again before each attempt, so the job sees them as they are when it
// runs:
//
//	struct SendInvoice {
//		invoice billing.Invoice @[laravel.queue.Model]
//		region  Region          @[laravel.queue.Model(connection: 'reporting')]
//	}
//
// The rows are read without their relationships, from the writer of the
// default connection, or of the connection named. A list keeps its stored
// order and leaves out a row that is gone; a model or an option of one
// whose row is gone ends the attempt with a MissingModelsError, which
// deletes the job, or fails it for good with fail_when_missing_models.
@[attribute]
pub struct Model {
pub:
	connection string
}

// MissingModelsError is a job whose models' rows are gone: the rows of
// model with keys.
pub struct MissingModelsError {
	Error
pub:
	job   string
	model string
	keys  []string
}

pub fn (e MissingModelsError) msg() string {
	noun := if e.keys.len > 1 { 'IDs' } else { 'ID' }
	return "queue: the job ${e.job} can't run, because no ${e.model} has the ${noun} ${e.keys.join(', ')} any more"
}

// ModelField is a job's field marked @[laravel.queue.Model].
struct ModelField {
	field      string
	connection string
}

// model_fields returns T's model fields, and what is wrong with them.
fn model_fields[T]() ([]ModelField, []string) {
	mut fields := []ModelField{}
	mut problems := []string{}
	$if T is $struct {
		sample := zero[T]()
		$for field in T.fields {
			if meta.has(field.attrs, 'Model') {
				mut problem := ''
				$if field.is_option {
					problem = check_optional_model(sample.$(field.name))
				} $else $if field.typ is $array {
					problem = check_many_models(sample.$(field.name))
				} $else {
					problem = check_model(sample.$(field.name))
				}
				if problem != '' {
					problems << 'the field ${typeof[T]().name}.${field.name} is marked @[laravel.queue.Model], so it holds a model, an option of one, or a list of them: ${problem}'
				}
				fields << ModelField{
					field:      field.name
					connection: meta.value(field.attrs, 'Model', 'connection') or { '' }
				}
			}
		}
	}
	return fields, problems
}

fn check_model[M](_ M) string {
	model.check_key[M]() or { return err.msg() }
	return ''
}

fn check_optional_model[M](_ ?M) string {
	model.check_key[M]() or { return err.msg() }
	return ''
}

fn check_many_models[M](_ []M) string {
	model.check_key[M]() or { return err.msg() }
	return ''
}

// json_name is the key jsontext writes a field under.
fn json_name(name string, attrs []string) string {
	for attr in attrs {
		if attr.starts_with('json:') {
			renamed := attr.all_after(':').trim_space().trim('\'"')
			if renamed != '' && renamed != '-' {
				return renamed
			}
		}
	}
	return name
}

// encode_with_models writes a job as JSON with each model field's model
// replaced by its key: a list of keys for a list, and null for an option
// that is none.
fn encode_with_models[T](job T) !string {
	fields, _ := model_fields[T]()
	if fields.len == 0 {
		return jsontext.encode(job)
	}
	mut keys := map[string]jinja.Value{}
	$for field in T.fields {
		if meta.has(field.attrs, 'Model') {
			name := json_name(field.name, field.attrs)
			owner := '${typeof[T]().name}\'s ${field.name}'
			$if field.is_option {
				keys[name] = optional_key(job.$(field.name), owner)!
			} $else $if field.typ is $array {
				keys[name] = many_keys(job.$(field.name), owner)!
			} $else {
				keys[name] = key_value(job.$(field.name), owner)!
			}
		}
	}
	whole := jsontext.value(job)
	mut out := jinja.new_value_map()
	for key in whole.try_iter()! {
		name := key.as_str() or { continue }
		out.insert(key, keys[name] or { whole.get_item(key)! })
	}
	return jinja.marshal(jinja.from_map(out))
}

fn key_value[M](m M, owner string) !jinja.Value {
	$if M is $struct {
		key := model.key_of(m)
		if db.is_zero(key) {
			return error('the job ${owner} field holds a ${typeof[M]().name} with no ID: create it before you dispatch the job')
		}
		return jsontext.value(key)
	}
	return error('the job ${owner} field holds a ${typeof[M]().name}, which isn\'t a model')
}

fn optional_key[M](m ?M, owner string) !jinja.Value {
	if v := m {
		return key_value(v, owner)
	}
	return jinja.none_value
}

fn many_keys[M](models []M, owner string) !jinja.Value {
	mut items := []jinja.Value{cap: models.len}
	for m in models {
		items << key_value(m, owner)!
	}
	return jinja.from_seq(items)
}

// Missing gathers the keys of the first model whose rows are gone, as the
// Go port's restore reports them.
struct Missing {
mut:
	group string
	model string
	keys  []string
}

fn (mut m Missing) add(group string, model_name string, key string) {
	if m.group == '' {
		m.group = group
		m.model = model_name
	}
	if m.group == group && key !in m.keys {
		m.keys << key
	}
}

// decode_with_models reads a job that encode_with_models wrote. With
// restore, it reads each model field's rows again through ctx, and fails
// with a MissingModelsError when one is gone; without, the model fields
// stay empty, for reading the job's options.
//
// A job's JSON that doesn't read as T is an UndecodableError; a query
// that fails is its own error, which the worker retries.
fn decode_with_models[T](ctx context.Context, data string, restore bool) !T {
	fields, _ := model_fields[T]()
	if fields.len == 0 {
		return json2.decode[T](data) or { return undecodable[T](err) }
	}
	whole := jinja.from_json(data) or { return undecodable[T](err) }
	if whole.kind() != .map {
		return undecodable[T](error('the job is a JSON ${whole.kind()}, not an object'))
	}
	mut names := map[string]bool{}
	$for field in T.fields {
		if meta.has(field.attrs, 'Model') {
			names[json_name(field.name, field.attrs)] = true
		}
	}
	mut rest := jinja.new_value_map()
	for key in whole.try_iter()! {
		name := key.as_str() or { continue }
		if name !in names {
			rest.insert(key, whole.get_item(key)!)
		}
	}
	mut job := json2.decode[T](jinja.marshal(jinja.from_map(rest))!) or {
		return undecodable[T](err)
	}
	if !restore {
		return job
	}
	mut missing := Missing{}
	$for field in T.fields {
		if meta.has(field.attrs, 'Model') {
			stored := whole.get_item(jinja.from_str(json_name(field.name, field.attrs))) or {
				jinja.none_value
			}
			connection := meta.value(field.attrs, 'Model', 'connection') or { '' }
			mut qctx := db.writer(ctx)
			if connection != '' {
				qctx = db.connection(qctx, connection)
			}
			$if field.is_option {
				row, found := find_optional(qctx, job.$(field.name), stored, connection, mut
					missing)!
				if found {
					job.$(field.name) = row
				} else {
					job.$(field.name) = none
				}
			} $else $if field.typ is $array {
				job.$(field.name) = find_many(qctx, job.$(field.name), stored, connection, mut
					missing)!
			} $else {
				job.$(field.name) = find_one(qctx, job.$(field.name), stored, connection, mut
					missing)!
			}
		}
	}
	if missing.group != '' {
		return MissingModelsError{
			job:   job_name_of[T]()
			model: missing.model
			keys:  missing.keys
		}
	}
	return job
}

fn undecodable[T](err IError) IError {
	return UndecodableError{
		job:   typeof[T]().name
		cause: err
	}
}

fn job_name_of[T]() string {
	sample := zero[T]()
	$if T is Named {
		return sample.job_name()
	}
	return typeof[T]().name
}

// stored_keys reads the keys a field stored, as values to query with and
// as text to match rows with.
fn stored_keys(stored jinja.Value) ![]jinja.Value {
	if stored.kind() == .none_ || stored.kind() == .undefined {
		return []jinja.Value{}
	}
	if stored.kind() == .seq {
		mut out := []jinja.Value{}
		for item in stored.try_iter()! {
			out << item
		}
		return out
	}
	return [stored]
}

fn db_key(key jinja.Value) db.Value {
	if key.kind() == .string {
		return db.Value(key.as_str() or { '' })
	}
	if n := key.as_i64() {
		return db.Value(n)
	}
	return db.Value(jinja.marshal(key) or { '' })
}

fn key_text(key jinja.Value) string {
	if key.kind() == .string {
		return key.as_str() or { '' }
	}
	return jinja.marshal(key) or { '' }
}

fn db_key_text(key db.Value) string {
	return key_text(jsontext.value(key))
}

// rows_by_key reads the rows of M with keys, without their relationships,
// by the text of their keys.
fn rows_by_key[M](ctx context.Context, keys []jinja.Value) !map[string]M {
	mut out := map[string]M{}
	if keys.len == 0 {
		return out
	}
	$if M is $struct {
		rows := model.find_many[M](ctx, keys.map(db_key(it)))!
		for row in rows {
			out[db_key_text(model.key_of(row))] = row
		}
	}
	return out
}

fn find_one[M](ctx context.Context, _ M, stored jinja.Value, connection string, mut missing Missing) !M {
	keys := stored_keys(stored)!
	rows := rows_by_key[M](ctx, keys)!
	for key in keys {
		if row := rows[key_text(key)] {
			return row
		}
		missing.add('${typeof[M]().name} ${connection}', typeof[M]().name, key_text(key))
	}
	return zero[M]()
}

fn find_optional[M](ctx context.Context, _ ?M, stored jinja.Value, connection string, mut missing Missing) !(M, bool) {
	keys := stored_keys(stored)!
	if keys.len == 0 {
		return zero[M](), false
	}
	rows := rows_by_key[M](ctx, keys)!
	if row := rows[key_text(keys[0])] {
		return row, true
	}
	missing.add('${typeof[M]().name} ${connection}', typeof[M]().name, key_text(keys[0]))
	return zero[M](), false
}

fn find_many[M](ctx context.Context, _ []M, stored jinja.Value, _ string, mut _ Missing) ![]M {
	keys := stored_keys(stored)!
	rows := rows_by_key[M](ctx, keys)!
	mut out := []M{}
	for key in keys {
		if row := rows[key_text(key)] {
			out << row
		}
	}
	return out
}

// without_model_relations returns a copy of a job whose models have no
// relationships, as a worker reads it back: what the fake records.
fn without_model_relations[T](job T) T {
	mut out := job
	$if T is $struct {
		$for field in T.fields {
			if meta.has(field.attrs, 'Model') {
				$if field.is_option {
					out.$(field.name) = strip_optional(out.$(field.name))
				} $else $if field.typ is $array {
					out.$(field.name) = strip_many(out.$(field.name))
				} $else {
					out.$(field.name) = strip_one(out.$(field.name))
				}
			}
		}
	}
	return out
}

fn strip_one[M](m M) M {
	return model.without_relations(m)
}

fn strip_optional[M](m ?M) ?M {
	if v := m {
		return model.without_relations(v)
	}
	return none
}

fn strip_many[M](models []M) []M {
	mut out := []M{cap: models.len}
	for m in models {
		out << model.without_relations[M](m)
	}
	return out
}

// check_models reports a model field that reads from a database the
// application doesn't have: connections are the names of its database
// connections, and has_db whether it has a default one.
pub fn (d Definition) check_models(connections []string, has_db bool) []string {
	mut problems := []string{}
	for f in d.models {
		if f.connection == '' {
			if !has_db {
				problems << 'queue: the job ${d.name} has model fields, which read from the default database, but the application has no database: set DATABASE_URL'
				break
			}
		} else if f.connection !in connections {
			problems << 'queue: the job ${d.name} reads its ${f.field} field from the database connection "${f.connection}", which isn\'t in config.database.connections'
		}
	}
	return problems
}
