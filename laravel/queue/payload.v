module queue

import context
import laravel.date
import laravel.jinja
import laravel.log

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
	group            string
	deduplication_id string
}

// Encoded is a job written for its payload.
struct Encoded {
	id          string
	job         string
	data        string
	debounce_id string
}

fn new_payload(ctx context.Context, e Encoded) Payload {
	return Payload{
		id:            e.id
		job:           e.job
		data:          e.data
		debounce_id:   e.debounce_id
		dispatched_at: date.now(ctx).unix()
	}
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
	if p.group != '' {
		m.insert(jinja.from_str('group'), jinja.from_str(p.group))
	}
	if p.deduplication_id != '' {
		m.insert(jinja.from_str('deduplication_id'), jinja.from_str(p.deduplication_id))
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
		group:            field_str(v, 'group')
		deduplication_id: field_str(v, 'deduplication_id')
	}
	if p.version != payload_version {
		return error("queue: the job ${p.job} was queued in payload format ${p.version}, which this application can't read")
	}
	return p
}

fn field(v jinja.Value, name string) jinja.Value {
	return v.get_item(jinja.from_str(name)) or { jinja.none_value }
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
