module feature

import context
import sync
import laravel.foundation
import laravel.jinja

// Features holds an application's feature store, its flags and the tests'
// fakes; laravel.new makes it from the application's options. Each
// request, job attempt, command and test gets a fresh one on its context,
// which remembers what it read, so repeated checks of a feature for one
// scope agree and read the store once. The module's functions, such as
// active and of, use the Features their context carries.
@[heap]
pub struct Features {
mut:
	shared &Shared = unsafe { nil }
	memo   &Memo   = unsafe { nil }
}

// Shared is what every Features of one application shares.
@[heap]
struct Shared {
mut:
	store Store
	flags map[string]Definition
	// defined holds the flags in name order.
	defined []Definition
	mu      &sync.Mutex = sync.new_mutex()
	fakes   map[string]voidptr
}

// new makes the features of an application, kept in store, and returns the
// problems with its flags: an empty name, or two flags with one name.
pub fn new(store Store, flags []Definition) (&Features, []string) {
	mut s := &Shared{
		store: store
	}
	mut problems := []string{}
	for flag in flags {
		name := flag.name()
		if name == '' {
			problems << 'feature: a feature needs a name'
		} else if name in s.flags {
			problems << 'feature: two features are named ${name}: give one of them another name'
		} else {
			s.flags[name] = flag
			s.defined << flag
		}
	}
	s.defined.sort_with_compare(fn (a &Definition, b &Definition) int {
		return compare_strings(a.name(), b.name())
	})
	return &Features{
		shared: s
		memo:   new_memo()
	}, problems
}

// fresh returns features that share f's store, flags and fakes, and
// remember nothing yet.
pub fn (f &Features) fresh() &Features {
	return &Features{
		shared: f.shared
		memo:   new_memo()
	}
}

// store returns the store that keeps the features' values.
pub fn (f &Features) store() Store {
	return f.shared.store
}

// value_of returns a flag's value for a scope whose type the caller
// doesn't know, as JSON's value: false when it's inactive. type_name names
// the scope's type: a value of it, or what a reference to it points to,
// when the flag checks a reference.
pub fn (f &Features) value_of(ctx context.Context, flag Definition, scope ScopeRef, type_name string) !jinja.Value {
	own(f, flag)
	want := flag.scope_type()
	if type_name != want && '&' + type_name != want {
		return error('feature: ${flag.name()} is checked for ${want}, not ${type_name}')
	}
	mut target := scope
	mut holder := scope.ptr
	if '&' + type_name == want {
		// The flag checks a reference, so it reads one from the pointer.
		target = ScopeRef{
			ptr: voidptr(&holder)
		}
	}
	encoded := flag.value_erased(ctx, f, target)!
	return shown(encoded)
}

const features_key = 'laravel.feature'

@[heap]
struct Box {
	features &Features
}

// with_features returns a context that carries features, as the
// application's.
pub fn with_features(ctx context.Context, f &Features) context.Context {
	return context.with_value(ctx, features_key, context.Any(&Box{f}))
}

// fresh gives a context's unit of work, such as a request, its own
// features that remember what they read.
pub fn fresh(ctx context.Context) context.Context {
	f := find_features(ctx) or { return ctx }
	return with_features(ctx, f.fresh())
}

fn find_features(ctx context.Context) ?&Features {
	carried := ctx.value(features_key) or { return none }
	if carried is &Box {
		return carried.features
	}
	return none
}

// from returns the features of ctx's unit of work. function names the
// function that needed them, for the panic.
fn from(ctx context.Context, function string) &Features {
	return find_features(ctx) or {
		panic('feature: ${function} needs the context of an application, such as a request, a job, a command or a test client')
	}
}

// features_of returns the features of the application ctx carries.
pub fn features_of(ctx context.Context) ?&Features {
	return find_features(ctx)
}

// defined returns the application's features, by name.
pub fn defined(ctx context.Context) []Definition {
	return from(ctx, 'feature.defined').shared.defined.clone()
}

// find returns the application's feature named name, such as one an admin
// page names.
pub fn find(ctx context.Context, name string) ?Definition {
	return from(ctx, 'feature.find').shared.flags[name] or { return none }
}

// own panics when the application doesn't list the flag, since listing it
// is part of the program.
fn own(f &Features, flag Definition) {
	listed := f.shared.flags[flag.name()] or {
		panic("feature: ${flag.name()} isn't one of the application's features: add it to laravel.Options.features, or to Registrar.features in the package that defines it")
	}
	if listed.scope_type() != flag.scope_type() {
		panic("feature: ${flag.name()} isn't one of the application's features: add it to laravel.Options.features, or to Registrar.features in the package that defines it")
	}
}

// owned returns the features of ctx's unit of work, once the application
// lists the flag.
fn owned[S, V](ctx context.Context, function string, flag &Flag[S, V]) &Features {
	f := from(ctx, function)
	own(f, Definition(flag))
	return f
}

// of returns the checks of features for a scope, such as a user or a team;
// a nil reference is a guest:
//
//	if feature.of(user).active(r, features.new_api)! { ... }
pub fn of[S](scope S) For[S] {
	return For[S]{
		scope: scope
	}
}

// guest returns the checks of features for a guest of a reference scope
// type, such as &User.
pub fn guest[S]() For[S] {
	return For[S]{
		scope: zero[S]()
	}
}

// active reports whether the application's own feature is active.
pub fn active[V](ctx context.Context, flag &Flag[Global, V]) !bool {
	got := flag.value(ctx, owned(ctx, 'feature.active', flag), Global{})!
	return !is_zero(got)
}

// value returns the application's own feature's value.
pub fn value[V](ctx context.Context, flag &Flag[Global, V]) !V {
	return flag.value(ctx, owned(ctx, 'feature.value', flag), Global{})
}

// activate stores true for the application's own bool feature.
pub fn activate(ctx context.Context, flag &Flag[Global, bool]) ! {
	flag.write(ctx, owned(ctx, 'feature.activate', flag), Global{}, true)!
}

// activate_with stores a value for the application's own feature; the zero
// value is an error, since it's inactive: call deactivate.
pub fn activate_with[V](ctx context.Context, flag &Flag[Global, V], value V) ! {
	f := owned(ctx, 'feature.activate_with', flag)
	activating(flag.name, value)!
	flag.write(ctx, f, Global{}, value)!
}

// deactivate stores the inactive zero value for the application's own
// feature.
pub fn deactivate[V](ctx context.Context, flag &Flag[Global, V]) ! {
	flag.write(ctx, owned(ctx, 'feature.deactivate', flag), Global{}, zero[V]())!
}

// forget deletes the stored value of the application's own feature, so the
// next check decides it again.
pub fn forget[V](ctx context.Context, flag &Flag[Global, V]) ! {
	flag.forget(ctx, owned(ctx, 'feature.forget', flag), Global{})!
}

// all returns the value of each of the application's own features, by
// name, false for an inactive one, reading the store once.
pub fn all(ctx context.Context) !map[string]jinja.Value {
	return all_for(ctx, from(ctx, 'feature.all'), Global{})
}

// load reads a feature for many scopes with one read of the store, and
// decides the ones it has no value for, so later checks for them don't
// read the store. Scopes the context's features remember keep their
// values.
//
//	feature.load(r, features.billing_v2, teams)!
pub fn load[S, V](ctx context.Context, flag &Flag[S, V], scopes []S) ! {
	f := owned(ctx, 'feature.load', flag)
	mut keys := map[string]S{}
	for scope in scopes {
		_, key, decided := flag.lookup(ctx, f, scope)
		if !decided {
			keys[key] = scope
		}
	}
	if keys.len == 0 {
		return
	}
	mut names := keys.keys()
	names.sort()
	mut store := f.shared.store
	stored := store.get(ctx, [flag.name], names)!
	for key in names {
		scope := keys[key] or { continue }
		raw := stored[pair(flag.name, key)] or {
			flag.settle(ctx, f, scope, key, '', false)!
			continue
		}
		flag.settle(ctx, f, scope, key, raw, true)!
	}
}

// for_everyone returns the changes of a feature's stored values for every
// scope at once.
pub fn for_everyone() Everyone {
	return Everyone{}
}

// fake pins a feature's value for every scope, for the rest of the
// application's life, without the store, as a test does:
//
//	feature.fake(client.context(), features.new_api, true)
pub fn fake[S, V](ctx context.Context, flag &Flag[S, V], value V) {
	mut f := owned(ctx, 'feature.fake', flag)
	f.shared.set_fake(flag.name, voidptr(&Fake[S, V]{
		value: value
	}))
}

// fake_using makes a feature's checks call using, without the store, as a
// test does, to give scopes values of their own. As a feature's function,
// using doesn't run for guests unless the flag is for_guests.
pub fn fake_using[S, V](ctx context.Context, flag &Flag[S, V], using fn (scope S) V) {
	mut f := owned(ctx, 'feature.fake_using', flag)
	f.shared.set_fake(flag.name, voidptr(&Fake[S, V]{
		using: using
	}))
}

@[heap]
struct Fake[S, V] {
	value V
	using fn (scope S) V = unsafe { nil }
}

fn (mut s Shared) set_fake(name string, pinned voidptr) {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.fakes[name] = pinned
}

fn (s &Shared) fake(name string) ?voidptr {
	mut sh := unsafe { s }
	sh.mu.lock()
	defer {
		sh.mu.unlock()
	}
	return sh.fakes[name] or { return none }
}

// For checks and changes features for one scope, from of. Its typed
// methods take a Flag of its scope type; value_of and set take a
// Definition, and check its scope type as they run.
pub struct For[S] {
	scope S
}

// active reports whether a feature is active for the scope: true for a
// bool feature, or a value that isn't zero.
pub fn (s For[S]) active[V](ctx context.Context, flag &Flag[S, V]) !bool {
	got := flag.value(ctx, owned(ctx, 'feature.For.active', flag), s.scope)!
	return !is_zero(got)
}

// value returns a feature's value for the scope:
//
//	color := feature.of(user).value(r, features.purchase_button)!
pub fn (s For[S]) value[V](ctx context.Context, flag &Flag[S, V]) !V {
	return flag.value(ctx, owned(ctx, 'feature.For.value', flag), s.scope)
}

// activate stores true for a bool feature on the scope. A guest can't
// change a feature that isn't for_guests.
pub fn (s For[S]) activate(ctx context.Context, flag &Flag[S, bool]) ! {
	flag.write(ctx, owned(ctx, 'feature.For.activate', flag), s.scope, true)!
}

// activate_with stores a value for a feature on the scope; the zero value
// is an error, since it's inactive: call deactivate.
pub fn (s For[S]) activate_with[V](ctx context.Context, flag &Flag[S, V], value V) ! {
	f := owned(ctx, 'feature.For.activate_with', flag)
	activating(flag.name, value)!
	flag.write(ctx, f, s.scope, value)!
}

// deactivate stores the inactive zero value for a feature on the scope.
pub fn (s For[S]) deactivate[V](ctx context.Context, flag &Flag[S, V]) ! {
	flag.write(ctx, owned(ctx, 'feature.For.deactivate', flag), s.scope, zero[V]())!
}

// forget deletes a feature's stored value for the scope, so the next check
// decides it again.
pub fn (s For[S]) forget[V](ctx context.Context, flag &Flag[S, V]) ! {
	flag.forget(ctx, owned(ctx, 'feature.For.forget', flag), s.scope)!
}

// all returns the value of each feature of the scope's type, by name,
// false for an inactive one, reading the store once, as a page's props:
// {"new_api": true, "purchase_button": "seafoam-green"}.
pub fn (s For[S]) all(ctx context.Context) !map[string]jinja.Value {
	return all_for(ctx, from(ctx, 'feature.For.all'), s.scope)
}

fn all_for[S](ctx context.Context, f &Features, scope S) !map[string]jinja.Value {
	mut values := map[string]jinja.Value{}
	mut wanted := []Definition{}
	mut wanted_keys := []string{}
	mut names := []string{}
	mut keys := []string{}
	mut holder := scope
	ref := ScopeRef{
		ptr: voidptr(&holder)
	}
	for flag in f.shared.defined {
		if flag.scope_type() != typeof[S]().name {
			continue
		}
		found := flag.lookup_erased(ctx, f, ref)
		if found.decided {
			values[flag.name()] = shown(found.value)
			continue
		}
		wanted << flag
		wanted_keys << found.key
		names << flag.name()
		if found.key !in keys {
			keys << found.key
		}
	}
	if wanted.len == 0 {
		return values
	}
	mut store := f.shared.store
	stored := store.get(ctx, names, keys)!
	for i, flag in wanted {
		key := wanted_keys[i]
		raw := stored[pair(flag.name(), key)] or { '' }
		encoded := flag.settle_erased(ctx, f, ref, key, raw, pair(flag.name(), key) in stored)!
		values[flag.name()] = shown(encoded)
	}
	return values
}

// value_of returns the value of a feature found by name for the scope,
// false when it's inactive. It fails for a feature of another scope type.
pub fn (s For[S]) value_of(ctx context.Context, flag Definition) !jinja.Value {
	f := from(ctx, 'feature.For.value_of')
	fits[S](f, flag)!
	mut holder := s.scope
	encoded := flag.value_erased(ctx, f, ScopeRef{
		ptr: voidptr(&holder)
	})!
	return shown(encoded)
}

// set stores a value given as JSON for a feature found by name, such as
// from an admin page: false or null deactivates it. A value that doesn't
// fit the feature's type is a ValueError, and changes nothing.
pub fn (s For[S]) set(ctx context.Context, flag Definition, value string) ! {
	f := from(ctx, 'feature.For.set')
	fits[S](f, flag)!
	mut holder := s.scope
	flag.set_erased(ctx, f, ScopeRef{
		ptr: voidptr(&holder)
	}, value)!
}

fn fits[S](f &Features, flag Definition) ! {
	own(f, flag)
	want := flag.scope_type()
	if want != typeof[S]().name {
		return error('feature: ${flag.name()} is checked for ${want}, not ${typeof[S]().name}')
	}
}

// activating fails for the zero value, which is inactive, so activating
// with it would deactivate the feature.
fn activating[V](name string, value V) ! {
	if is_zero(value) {
		return error("feature: ${name} can't activate with the zero value, which is inactive: call deactivate")
	}
}

// Everyone changes or deletes a feature's stored values for every scope at
// once, from for_everyone. A scope with no stored value still decides the
// feature on its next check, so change the feature's function too when a
// rollout is done.
pub struct Everyone {}

// activate stores true over every stored value of a bool feature.
pub fn (e Everyone) activate[S](ctx context.Context, flag &Flag[S, bool]) ! {
	update_all(ctx, owned(ctx, 'feature.Everyone.activate', flag), flag.name, true)!
}

// activate_with stores a value over every stored value of a feature; the
// zero value is an error: call deactivate.
pub fn (e Everyone) activate_with[S, V](ctx context.Context, flag &Flag[S, V], value V) ! {
	f := owned(ctx, 'feature.Everyone.activate_with', flag)
	activating(flag.name, value)!
	update_all(ctx, f, flag.name, value)!
}

// deactivate stores the inactive zero value over every stored value of a
// feature.
pub fn (e Everyone) deactivate[S, V](ctx context.Context, flag &Flag[S, V]) ! {
	update_all(ctx, owned(ctx, 'feature.Everyone.deactivate', flag), flag.name, zero[V]())!
}

// forget deletes every stored value of a feature, so every scope decides
// it again on its next check.
pub fn (e Everyone) forget[S, V](ctx context.Context, flag &Flag[S, V]) ! {
	mut f := owned(ctx, 'feature.Everyone.forget', flag)
	mut store := f.shared.store
	store.purge(ctx, [flag.name])!
	f.memo.forget_feature(flag.name)
}

fn update_all[V](ctx context.Context, f &Features, name string, value V) ! {
	encoded := encode(name, value)!
	mut store := f.shared.store
	store.update_all(ctx, name, encoded)!
	f.memo.forget_feature(name)
}

// Memo holds the values one Features read or decided, as the store keeps
// them.
@[heap]
struct Memo {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	values map[string]string
}

fn new_memo() &Memo {
	return &Memo{}
}

fn (m &Memo) get(name string, scope string) ?string {
	mut memo := unsafe { m }
	memo.mu.lock()
	defer {
		memo.mu.unlock()
	}
	return memo.values[pair(name, scope)] or { return none }
}

// publish keeps a value unless the memo has one already, and returns the
// one it keeps.
fn (m &Memo) publish(name string, scope string, encoded string) string {
	mut memo := unsafe { m }
	memo.mu.lock()
	defer {
		memo.mu.unlock()
	}
	key := pair(name, scope)
	if earlier := memo.values[key] {
		return earlier
	}
	memo.values[key] = encoded
	return encoded
}

fn (m &Memo) put(name string, scope string, encoded string) {
	mut memo := unsafe { m }
	memo.mu.lock()
	memo.values[pair(name, scope)] = encoded
	memo.mu.unlock()
}

fn (m &Memo) forget(name string, scope string) {
	mut memo := unsafe { m }
	memo.mu.lock()
	memo.values.delete(pair(name, scope))
	memo.mu.unlock()
}

fn (m &Memo) forget_feature(name string) {
	mut memo := unsafe { m }
	memo.mu.lock()
	prefix := name + '\0'
	for key in memo.values.keys() {
		if key.starts_with(prefix) {
			memo.values.delete(key)
		}
	}
	memo.mu.unlock()
}

// value_for_request returns a feature's value as the request sees it,
// false when it's inactive: the application's own feature's, or the
// logged-in user's, a guest's when no one is. It fails for a feature of
// another scope than the user's type, and when no auth middleware ran.
pub fn value_for_request(ctx context.Context, flag Definition) !jinja.Value {
	f := from(ctx, 'feature.value_for_request')
	if flag.is_global() {
		mut global := Global{}
		return f.value_of(ctx, flag, ScopeRef{
			ptr: voidptr(&global)
		}, 'feature.Global')
	}
	user := foundation.current_user(ctx) or {
		return error('feature: ${flag.name()} needs a scope, or a request with authentication middleware')
	}
	return f.value_of(ctx, flag, ScopeRef{
		ptr: user.ptr
	}, user.type_name)
}

// scope_of_request returns the request's logged-in user as a feature's
// scope of type S, a nil reference for a guest. It fails when no auth
// middleware ran, or it logs in another type.
pub fn scope_of_request[S](ctx context.Context) !S {
	user := foundation.current_user(ctx) or {
		return error('feature: no authentication middleware ran for the request, so it has no ${typeof[S]().name}')
	}
	want := typeof[S]().name
	if want == '&' + user.type_name {
		mut holder := user.ptr
		return unsafe { *(&S(voidptr(&holder))) }
	}
	if want == user.type_name {
		if isnil(user.ptr) {
			return zero[S]()
		}
		return unsafe { *(&S(user.ptr)) }
	}
	return error('feature: the request logs in ${user.type_name}, not ${want}')
}

// zero_scope is a scope type's zero value, such as Global{}.
pub fn zero_scope[S]() S {
	return zero[S]()
}
