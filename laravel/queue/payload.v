module queue

import context
import laravel.date
import laravel.jinja
import laravel.jsontext
import laravel.log
import laravel.tracing

// Payload is what a driver keeps for a queued job: the Go port's payload
// JSON, {"version":1,"id":...,"job":...,"data":{...},"dispatched_at":...}.
struct Payload {
mut:
	version          int = payload_version
	id               string
	job              string
	data             string // the job's fields, as JSON
	dispatched_at    i64
	debounce_id      string
	// chain is the rest of the job's chain, and batch the ID of its batch.
	chain            ChainSpec
	batch            string
	group            string
	deduplication_id string
	// unique_key is a Unique job's lock, and unique_owner the token that
	// holds it.
	unique_key   string
	unique_owner string
	// trace is the trace context of the span that dispatched the job,
	// which each attempt continues.
	trace map[string]string
	// context and hidden_context are the logged and hidden values of the
	// context that dispatched the job, as JSON objects.
	context        string
	hidden_context string
	// value is the dispatched job with its models read back, for a fake to
	// return, when it has model fields; it isn't stored.
	value voidptr
}

// Encoded is a job written for its payload.
struct Encoded {
	id          string
	job         string
	data        string
	debounce_id string
	unique_key  string
	value       voidptr
}

fn new_payload(ctx context.Context, e Encoded) Payload {
	return Payload{
		id:            e.id
		job:           e.job
		data:          e.data
		debounce_id:   e.debounce_id
		unique_key:    e.unique_key
		value:         e.value
		dispatched_at: date.now(ctx).unix()
	}
}

// carry takes what the context that dispatches the job carries, so its
// runs have it too: the trace context of its span and its log values.
fn (mut p Payload) carry(ctx context.Context) ! {
	p.trace = tracing.carrier(ctx)
	p.context, p.hidden_context = log.carry(ctx) or {
		return error('queue: the job ${p.job} can\'t carry its context: ${err.msg()}')
	}
}

// restore gives a worker's context the values the job carried, and the
// job's name and ID for its logs.
fn (p &Payload) restore(ctx context.Context) !context.Context {
	rctx := log.restore(ctx, p.context, p.hidden_context) or {
		return error("queue: the context of the job ${p.job} couldn't be read: ${err.msg()}")
	}
	return p.entry(rctx)
}

// entry adds the job's name and ID to the lines the job logs.
fn (p &Payload) entry(ctx context.Context) context.Context {
	return log.with_entry(ctx, log.attr('job', p.job), log.attr('job_id', p.id))
}

// encode writes the payload in the Go port's field order.
fn (p &Payload) encode() !string {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('version'), jinja.from_i64(p.version))
	m.insert(jinja.from_str('id'), jinja.from_str(p.id))
	m.insert(jinja.from_str('job'), jinja.from_str(p.job))
	data := jinja.from_json(p.data) or {
		return error("queue: the job ${p.job} couldn't be encoded: ${err.msg()}")
	}
	m.insert(jinja.from_str('data'), data)
	m.insert(jinja.from_str('dispatched_at'), jinja.from_i64(p.dispatched_at))
	if p.debounce_id != '' {
		m.insert(jinja.from_str('debounce_id'), jinja.from_str(p.debounce_id))
	}
	if !p.chain.is_zero() {
		m.insert(jinja.from_str('chain'), chain_value(p.chain))
	}
	if p.batch != '' {
		m.insert(jinja.from_str('batch'), jinja.from_str(p.batch))
	}
	if p.group != '' {
		m.insert(jinja.from_str('group'), jinja.from_str(p.group))
	}
	if p.deduplication_id != '' {
		m.insert(jinja.from_str('deduplication_id'), jinja.from_str(p.deduplication_id))
	}
	if p.unique_key != '' {
		mut unique := jinja.new_value_map()
		unique.insert(jinja.from_str('key'), jinja.from_str(p.unique_key))
		unique.insert(jinja.from_str('owner'), jinja.from_str(p.unique_owner))
		m.insert(jinja.from_str('unique'), jinja.from_map(unique))
	}
	if p.trace.len > 0 {
		mut trace := jinja.new_value_map()
		for key, value in p.trace {
			trace.insert(jinja.from_str(key), jinja.from_str(value))
		}
		m.insert(jinja.from_str('trace'), jsontext.sorted(jinja.from_map(trace)))
	}
	for key, text in {
		'context':        p.context
		'hidden_context': p.hidden_context
	} {
		if text != '' {
			value := jinja.from_json(text) or {
				return error("queue: the job ${p.job} couldn't carry its context: ${err.msg()}")
			}
			m.insert(jinja.from_str(key), value)
		}
	}
	return jinja.marshal(jinja.from_map(m), jinja.MarshalOptions{}) or {
		return error("queue: the job ${p.job} couldn't be encoded: ${err.msg()}")
	}
}

// decode_payload reads a payload that encode wrote.
fn decode_payload(data string) !Payload {
	v := jinja.from_json(data) or { return error("queue: a queued job couldn't be read: ${err.msg()}") }
	if v.kind() != .map {
		return error("queue: a queued job couldn't be read: it isn't a JSON object")
	}
	p := Payload{
		version:          int(field_i64(v, 'version'))
		id:               field_str(v, 'id')
		job:              field_str(v, 'job')
		data:             jinja.marshal(field(v, 'data'), jinja.MarshalOptions{}) or { 'null' }
		dispatched_at:    field_i64(v, 'dispatched_at')
		debounce_id:      field_str(v, 'debounce_id')
		chain:            chain_from(field(v, 'chain'))
		batch:            field_str(v, 'batch')
		group:            field_str(v, 'group')
		deduplication_id: field_str(v, 'deduplication_id')
		unique_key:       field_str(field(v, 'unique'), 'key')
		unique_owner:     field_str(field(v, 'unique'), 'owner')
		trace:            string_map(v, 'trace')
		context:          object_text(v, 'context')
		hidden_context:   object_text(v, 'hidden_context')
	}
	if p.version != payload_version {
		return error("queue: the job ${p.job} was queued in payload format ${p.version}, which this application can't read")
	}
	return p
}

fn field(v jinja.Value, name string) jinja.Value {
	return v.get_item(jinja.from_str(name)) or { jinja.none_value }
}

fn string_map(v jinja.Value, name string) map[string]string {
	mut out := map[string]string{}
	item := field(v, name)
	if item.kind() != .map {
		return out
	}
	for key in item.try_iter() or { return out } {
		k := key.as_str() or { continue }
		value := item.get_item(key) or { continue }
		out[k] = value.as_str() or { continue }
	}
	return out
}

fn object_text(v jinja.Value, name string) string {
	item := field(v, name)
	if item.kind() != .map {
		return ''
	}
	return jinja.marshal(item, jinja.MarshalOptions{}) or { '' }
}

fn field_str(v jinja.Value, name string) string {
	return field(v, name).as_str() or { '' }
}

fn field_i64(v jinja.Value, name string) i64 {
	return field(v, name).as_i64() or { 0 }
}

// stored_name reads the job's name and ID from a payload that may not
// decode.
fn stored_name(data string) (string, string) {
	v := jinja.from_json(data) or { return '', '' }
	if v.kind() != .map {
		return '', ''
	}
	return field_str(v, 'job'), field_str(v, 'id')
}
