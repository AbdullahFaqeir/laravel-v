module log

import context

// Values the context gives its records, as the Go port's log package keeps
// them: the logged ones, written with every record logged with the context.
const attrs_key = 'laravel.log.attrs'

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
