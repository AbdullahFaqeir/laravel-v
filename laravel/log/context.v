module log

import context

// Values the context gives its records, as the Go port's log package keeps
// them: the logged ones, written with every record logged with the context.
const attrs_key = 'laravel.log.attrs'
const entry_key = 'laravel.log.entry'
const request_id_key = 'laravel.log.request_id'
const cloud_request_id_key = 'laravel.log.cloud_request_id'

struct Logged {
	attrs []Attr
}

// with returns a copy of ctx whose records include attrs, after the ones
// it already gives; a key given again replaces its value where it was.
pub fn with(ctx context.Context, attrs ...Attr) context.Context {
	return context.with_value(ctx, attrs_key, context.Any(&Logged{
		attrs: merge(attrs_of(ctx), attrs)
	}))
}

// with_entry returns a copy of ctx whose work also has attrs, such as
// command=posts:prune, as the Go port's values.WithEntry: a key replaces
// one of the same key. They are logged with every record and don't cross
// into queued jobs.
pub fn with_entry(ctx context.Context, attrs ...Attr) context.Context {
	return context.with_value(ctx, entry_key, context.Any(&Logged{
		attrs: merge(entry_of(ctx), attrs)
	}))
}

// entry_of returns the attributes of the work ctx runs for.
pub fn entry_of(ctx context.Context) []Attr {
	v := ctx.value(entry_key) or { return []Attr{} }
	if v is &Logged {
		return v.attrs.clone()
	}
	return []Attr{}
}

// with_request_id returns a copy of ctx that carries an HTTP request's ID,
// which its records carry as request_id.
pub fn with_request_id(ctx context.Context, id string) context.Context {
	return context.with_value(ctx, request_id_key, context.Any(id))
}

// request_id returns the HTTP request ID ctx carries, or ''.
pub fn request_id(ctx context.Context) string {
	v := ctx.value(request_id_key) or { return '' }
	if v is string {
		return v
	}
	return ''
}

// with_cloud_request_id returns a copy of ctx that carries Laravel Cloud's
// ID of the request, logged as cloud_request_id.
pub fn with_cloud_request_id(ctx context.Context, id string) context.Context {
	return context.with_value(ctx, cloud_request_id_key, context.Any(id))
}

// cloud_request_id returns Laravel Cloud's request ID ctx carries, or ''.
pub fn cloud_request_id(ctx context.Context) string {
	v := ctx.value(cloud_request_id_key) or { return '' }
	if v is string {
		return v
	}
	return ''
}

// merge is the Go port's values.merge: an added key replaces the value
// where it already is, and new keys follow in order.
fn merge(attrs []Attr, added []Attr) []Attr {
	mut out := attrs.clone()
	for a in added {
		mut found := false
		for i, b in out {
			if b.key == a.key {
				out[i] = a
				found = true
				break
			}
		}
		if !found {
			out << a
		}
	}
	return out
}

// without returns a copy of ctx whose records leave out keys.
pub fn without(ctx context.Context, keys ...string) context.Context {
	kept := attrs_of(ctx).filter(it.key !in keys)
	return context.with_value(ctx, attrs_key, context.Any(&Logged{
		attrs: kept
	}))
}

// attrs_of returns the values a context gives its records, in the order
// they were added.
pub fn attrs_of(ctx context.Context) []Attr {
	v := ctx.value(attrs_key) or { return []Attr{} }
	if v is &Logged {
		return v.attrs.clone()
	}
	return []Attr{}
}

// value_of returns one value a context gives its records.
pub fn value_of(ctx context.Context, key string) ?Value {
	for a in attrs_of(ctx) {
		if a.key == key {
			return a.value
		}
	}
	return none
}
