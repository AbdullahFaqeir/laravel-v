// Module feature manages feature flags, as the Go port's feature package,
// so a change can roll out gradually, such as a new API for staff first,
// then for one customer in a hundred.
//
// A feature is a Flag made with define, from a function that decides its
// first value for a scope, such as a user, a team, or Global. The store
// keeps that value, so later checks read it back instead of deciding again:
//
//	pub const new_api = feature.define[&User, bool]('new_api', fn (ctx context.Context, user &User) !bool {
//		return user.is_staff || lottery.odds(1, 100).draw(ctx)
//	})
//
// List the application's flags in laravel.Options.features, and check one
// for a scope with feature.of, passing the context of a request, job,
// command or test:
//
//	if feature.of(user).active(r, features.new_api)! { ... }
//
// A feature's value is a bool, or any value JSON can carry, such as a
// variant's name or a struct of settings. Its zero value (false, '', a
// zero struct, none) is inactive.
module feature

import context

// Scope is what a feature is decided for, such as a user or a team.
// feature_scope is its key in the store, which must stay the same across
// deploys, since a changed key leaves the values stored under the old one
// behind. key_of makes one:
//
//	fn (t &Team) feature_scope() string {
//		return feature.key_of('Team', t.id)
//	}
pub interface Scope {
	feature_scope() string
}

// key_of writes a scope's key from a short, stable kind and an ID, such as
// Team|42.
pub fn key_of[T](kind string, id T) string {
	return '${kind}|${id}'
}

// Global is the scope of the application's own features, which have one
// value for everyone, such as a maintenance banner. The module's functions
// without a scope, such as feature.active, check them.
pub struct Global {}

// feature_scope is the key the store keeps application-wide values under.
pub fn (g Global) feature_scope() string {
	return '__laravel_global'
}

// guest_key is the scope guests share, as Laravel's other implementations
// keep it.
const guest_key = '__laravel_null'

// Flag is a feature with a stable name, and the function that decides its
// first value, of type V, for a scope of type S. Make flags with define,
// as constants, and list them in laravel.Options.features (or
// Registrar.features in a package); set with_before and for_guests where
// the flag is defined.
//
// A nil reference is a guest, such as a visitor who isn't logged in, so a
// feature that guests may have is checked for a reference type, such as
// &User.
@[heap]
pub struct Flag[S, V] {
	name    string
	resolve fn (ctx context.Context, scope S) !V = unsafe { nil }
mut:
	before fn (ctx context.Context, scope S) ?V = unsafe { nil }
	guests bool
}

// define makes a feature named name, decided by resolve. The first check
// for a scope runs resolve, and the store keeps its value for later
// checks; an error from resolve stores nothing, so the next check runs it
// again. The store keys values by name, so renaming a feature leaves its
// stored values behind. Values are stored as JSON, and one that no longer
// decodes as V is decided again. A guest has the feature inactive, without
// resolve running, unless the flag is for_guests.
pub fn define[S, V](name string, resolve fn (ctx context.Context, scope S) !V) &Flag[S, V] {
	return &Flag[S, V]{
		name:    name
		resolve: resolve
	}
}

// name is the feature's name in the store.
pub fn (f &Flag[S, V]) name() string {
	return f.name
}

// with_before returns the flag with a hook that runs before each check
// reads the store: a value it returns is the check's, and the stored value
// stays as it was; none lets the check go on.
//
//	pub const new_checkout = feature.define[&User, bool]('new_checkout', decide).with_before(fn (ctx context.Context, user &User) ?bool {
//		if os.getenv('CHECKOUT_PAUSED') != 'true' {
//			return none
//		}
//		return user.is_staff
//	})
pub fn (f &Flag[S, V]) with_before(hook fn (ctx context.Context, scope S) ?V) &Flag[S, V] {
	mut flag := unsafe { f }
	flag.before = hook
	return flag
}

// for_guests returns the flag deciding guests too: its function and its
// before hook run for them, with a nil scope, and all guests share one
// stored value.
pub fn (f &Flag[S, V]) for_guests() &Flag[S, V] {
	mut flag := unsafe { f }
	flag.guests = true
	return flag
}

// Definition is a Flag of any scope and value, as the application lists
// its flags, and find returns them by name. Only Flag implements it.
pub interface Definition {
	// name is the feature's name in the store.
	name() string
	// is_global reports whether the feature is the application's own, with
	// the scope Global.
	is_global() bool
	// scope_type names the type of the feature's scope, such as &User.
	scope_type() string
	lookup_erased(ctx context.Context, f &Features, scope ScopeRef) Lookup
	settle_erased(ctx context.Context, f &Features, scope ScopeRef, key string, stored string, found bool) !string
	value_erased(ctx context.Context, f &Features, scope ScopeRef) !string
	set_erased(ctx context.Context, f &Features, scope ScopeRef, value string) !
}

// is_global reports whether the feature is the application's own.
pub fn (f &Flag[S, V]) is_global() bool {
	$if S is Global {
		return true
	}
	return false
}

// scope_type names the type of the feature's scope.
pub fn (f &Flag[S, V]) scope_type() string {
	return typeof[S]().name
}

// ScopeRef points to a scope whose type the code holding it doesn't know:
// a value of the feature's scope type.
pub struct ScopeRef {
pub:
	ptr voidptr
}

// scope_of reads a scope back from a reference to it.
fn scope_of[S](scope ScopeRef) S {
	if isnil(scope.ptr) {
		return zero[S]()
	}
	return unsafe { *(&S(scope.ptr)) }
}

// zero is S's zero value: a nil reference for a reference type.
fn zero[S]() S {
	return unsafe { *(&S(vcalloc(int(sizeof(S))))) }
}

// is_guest reports whether a scope is a guest: a nil reference.
fn is_guest[S](scope S) bool {
	$if S is $pointer {
		return isnil(scope)
	}
	return false
}

// key_for is the store's key of a scope, the guests' for a nil one.
fn key_for[S](scope S) string {
	if is_guest(scope) {
		return guest_key
	}
	return scope.feature_scope()
}
