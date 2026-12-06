module feature

import context
import x.json2
import laravel.jinja
import laravel.jsontext
import laravel.log

// inactive is how the store keeps an inactive value, as Laravel's other
// implementations do.
const inactive = 'false'

// Lookup is a check decided without the store, with its value as the
// store keeps it, or the key to read.
pub struct Lookup {
pub:
	value   string
	key     string
	decided bool
}

// value is the feature's value for the scope. In order: a fake, the guest
// rule, the before hook, what f already read, the store, and last the
// feature's function, whose value is stored.
fn (flag &Flag[S, V]) value(ctx context.Context, f &Features, scope S) !V {
	looked, key, decided := flag.lookup(ctx, f, scope)
	if decided {
		return looked
	}
	mut store := f.shared.store
	stored := store.get(ctx, [flag.name], [key])!
	raw := stored[pair(flag.name, key)] or { return flag.settle(ctx, f, scope, key, '', false) }
	return flag.settle(ctx, f, scope, key, raw, true)
}

// lookup decides the value without the store when it can, and otherwise
// returns the key to read.
fn (flag &Flag[S, V]) lookup(ctx context.Context, f &Features, scope S) (V, string, bool) {
	guest := is_guest(scope) && !flag.guests
	if found := f.shared.fake(flag.name) {
		pinned := unsafe { &Fake[S, V](found) }
		if isnil(pinned.using) {
			return pinned.value, '', true
		}
		if guest {
			return zero[V](), '', true
		}
		return pinned.using(scope), '', true
	}
	if guest {
		return zero[V](), '', true
	}
	if !isnil(flag.before) {
		if hooked := flag.before(ctx, scope) {
			return hooked, '', true
		}
	}
	key := key_for(scope)
	if encoded := f.memo.get(flag.name, key) {
		remembered, ok := decode[V](encoded)
		if ok {
			return remembered, key, true
		}
	}
	return zero[V](), key, false
}

// settle returns the stored value when it decodes, or else runs the
// feature's function and stores its value. When another check stores a
// value first, that value wins.
fn (flag &Flag[S, V]) settle(ctx context.Context, f &Features, scope S, key string, stored string, found bool) !V {
	if found {
		kept, ok := decode[V](stored)
		if ok {
			return published[V](f, flag.name, key, stored, kept)
		}
	}
	decided := flag.resolve(ctx, scope) or {
		return error('feature: deciding ${flag.name} for ${key}: ${err.msg()}')
	}
	encoded := encode(flag.name, decided)!
	mut replace := found
	if !found {
		mut store := f.shared.store
		earlier, added := store.add(ctx, flag.name, key, encoded)!
		if !added {
			won, ok := decode[V](earlier)
			if ok {
				return published[V](f, flag.name, key, earlier, won)
			}
			replace = true
		}
	}
	if replace {
		log.default_logger().warn(ctx, 'the stored value of feature ${flag.name} for ${key} no longer decodes as a ${typeof[V]().name}, so it was decided again')
		mut store := f.shared.store
		store.set(ctx, flag.name, key, encoded)!
	}
	return published[V](f, flag.name, key, encoded, decided)
}

// published keeps a value in the memo unless it has one already, and
// returns the one it keeps, so checks that race agree.
fn published[V](f &Features, name string, key string, encoded string, value V) V {
	kept := f.memo.publish(name, key, encoded)
	if kept == encoded {
		return value
	}
	earlier, _ := decode[V](kept)
	return earlier
}

// write stores the value for the scope.
fn (flag &Flag[S, V]) write(ctx context.Context, f &Features, scope S, value V) ! {
	flag.changeable(scope)!
	encoded := encode(flag.name, value)!
	key := key_for(scope)
	mut store := f.shared.store
	store.set(ctx, flag.name, key, encoded)!
	f.memo.put(flag.name, key, encoded)
}

// forget deletes the scope's stored value.
fn (flag &Flag[S, V]) forget(ctx context.Context, f &Features, scope S) ! {
	flag.changeable(scope)!
	key := key_for(scope)
	mut store := f.shared.store
	store.forget(ctx, flag.name, key)!
	f.memo.forget(flag.name, key)
}

fn (flag &Flag[S, V]) changeable(scope S) ! {
	if is_guest(scope) && !flag.guests {
		return error("feature: ${flag.name} can't change for a guest, since it doesn't run for guests: call for_guests where it's defined")
	}
}

fn (flag &Flag[S, V]) lookup_erased(ctx context.Context, f &Features, scope ScopeRef) Lookup {
	looked, key, decided := flag.lookup(ctx, f, scope_of[S](scope))
	if !decided {
		return Lookup{
			key: key
		}
	}
	return Lookup{
		value:   encode(flag.name, looked) or { inactive }
		key:     key
		decided: true
	}
}

fn (flag &Flag[S, V]) settle_erased(ctx context.Context, f &Features, scope ScopeRef, key string, stored string, found bool) !string {
	settled := flag.settle(ctx, f, scope_of[S](scope), key, stored, found)!
	return encode(flag.name, settled)
}

fn (flag &Flag[S, V]) value_erased(ctx context.Context, f &Features, scope ScopeRef) !string {
	got := flag.value(ctx, f, scope_of[S](scope))!
	return encode(flag.name, got)
}

// set_erased stores a value that came as JSON, such as from an admin page,
// once it fits the feature's type: null and false deactivate it.
fn (flag &Flag[S, V]) set_erased(ctx context.Context, f &Features, scope ScopeRef, value string) ! {
	mut typed := zero[V]()
	if value != 'null' && value != inactive {
		typed = decode_strict[V](value) or {
			return ValueError{
				feature: flag.name
				cause:   err
			}
		}
	}
	flag.write(ctx, f, scope_of[S](scope), typed)!
}

// ValueError is a value set by name that doesn't fit the feature's type.
// It answers 422, as a validation error.
pub struct ValueError {
	Error
pub:
	feature string
	cause   IError
}

pub fn (e ValueError) msg() string {
	return "The value doesn't fit the ${e.feature} feature: ${e.cause.msg()}"
}

pub fn (e ValueError) code() int {
	return 422
}

// unwrap is the error's cause.
pub fn (e ValueError) unwrap() IError {
	return e.cause
}

// is_zero reports whether a value is its type's zero value, which is
// inactive.
fn is_zero[V](value V) bool {
	$if V is bool {
		return !value
	}
	return (jsontext.encode(value) or { '' }) == (jsontext.encode(zero[V]()) or { '' })
}

// encode returns the value as the store keeps it: false when it's
// inactive, and its JSON otherwise.
fn encode[V](name string, value V) !string {
	if is_zero(value) {
		return inactive
	}
	raw := jsontext.encode(value) or {
		return error('feature: encoding the value of ${name}: ${err.msg()}')
	}
	if raw == inactive {
		return error('feature: the value of ${name} encodes as false, which the store keeps as inactive')
	}
	return raw
}

// decode returns the stored value, and reports false when it doesn't fit
// the type, so the feature is decided again. A bool feature is active for
// any stored value but false, as in Laravel's other implementations.
fn decode[V](stored string) (V, bool) {
	if stored == inactive {
		return zero[V](), true
	}
	$if V is bool {
		return true, true
	}
	decoded := decode_strict[V](stored) or { return zero[V](), false }
	return decoded, true
}

fn decode_strict[V](stored string) !V {
	$if V is bool {
		if stored == 'true' {
			return true
		}
		return error('expected a bool, got ${stored}')
	}
	return json2.decode[V](stored)
}

// shown is how all lists a value: false when it's inactive.
fn shown(encoded string) jinja.Value {
	if encoded == inactive {
		return jinja.from_bool(false)
	}
	return jinja.from_json(encoded) or { jinja.from_bool(false) }
}
