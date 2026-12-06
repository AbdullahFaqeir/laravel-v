// Feature flags in an application, as the Go port's feature_test.go checks
// them: decisions stored once per scope, rich values, guests, before hooks,
// changes for one scope and for everyone, application-wide features, load
// and all, RequireFeature, fakes, features found by name, feature:purge,
// and the problems that stop an application.
module laraveltest

import context
import sync
import x.json2
import laravel
import laravel.auth
import laravel.config
import laravel.console
import laravel.feature
import laravel.jinja
import laravel.middleware
import laravel.routing
import laravel.web

struct FlagUser {
	id    i64
	staff bool
}

fn (u &FlagUser) feature_scope() string {
	return feature.key_of('User', u.id)
}

struct FlagTeam {
	id    i64
	seats int
}

fn (t &FlagTeam) feature_scope() string {
	return feature.key_of('Team', t.id)
}

// flag_request_user is the user that the X-User header names, or a guest.
fn flag_request_user(mut r web.Request) !&FlagUser {
	id := r.header_value('X-User')
	if id == '' {
		return unsafe { nil }
	}
	n := id.i64()
	return &FlagUser{
		id:    n
		staff: n == 1
	}
}

// json_of writes feature values as a JSON body.
fn json_of(values map[string]jinja.Value) web.Response {
	mut m := jinja.new_value_map()
	mut keys := values.keys()
	keys.sort()
	for key in keys {
		m.insert(jinja.from_str(key), values[key] or { jinja.none_value })
	}
	text := jinja.marshal(jinja.from_map(m), jinja.MarshalOptions{}) or { '{}' }
	return web.json(json2.decode[json2.Any](text) or { json2.Any('') })
}

// flag_app is an application with these features, kept in store, and a
// route that reports their values for the user X-User names.
fn flag_app(flags []feature.Definition, store feature.Store) &Client {
	return new(flag_options(flags, store))
}

fn flag_options(flags []feature.Definition, store feature.Store) laravel.Options {
	return laravel.Options{
		root:          '/nonexistent-laravel-root'
		env:           {
			'APP_ENV': 'testing'
		}
		features:      flags
		feature_store: store
		routes:        laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/features', fn (mut r web.Request) web.Response {
					user := flag_request_user(mut r) or { return web.fail(err) }
					all := feature.of(user).all(r) or { return web.fail(err) }
					return json_of(all)
				})
			}
		}
	}
}

fn stored_values(store feature.Store, name string, scopes []string) map[string]string {
	mut s := store
	values := s.get(context.background(), [name], scopes) or { panic(err) }
	mut got := map[string]string{}
	for key, value in values {
		_, scope := feature.split_pair(key)
		got[scope] = value
	}
	return got
}

@[heap]
struct FlagCounter {
mut:
	mu sync.Mutex
	n  int
}

fn (mut c FlagCounter) add() int {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	c.n++
	return c.n
}

fn (mut c FlagCounter) count() int {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.n
}

fn any_map(values map[string]json2.Any) map[string]json2.Any {
	return values
}

fn test_a_feature_is_decided_once_for_each_scope_and_then_read_from_the_store() {
	mut decided := &FlagCounter{}
	new_api := feature.define[&FlagUser, bool]('new_api', fn [mut decided] (_ context.Context, _ &FlagUser) !bool {
		// Only the first decision is true, so a value decided again shows.
		return decided.add() == 1
	})
	store := feature.new_memory_store()
	client := flag_app([feature.Definition(new_api)], store)

	client.with_header('X-User', '7').get('/features').assert_json(any_map({
		'new_api': json2.Any(true)
	}))
	client.with_header('X-User', '7').get('/features').assert_json(any_map({
		'new_api': json2.Any(true)
	}))
	client.with_header('X-User', '8').get('/features').assert_json(any_map({
		'new_api': json2.Any(false)
	}))
	assert decided.count() == 2, 'the function ran ${decided.count()} times, want once for each of the 2 users'
	assert stored_values(store, 'new_api', ['User|7', 'User|8']) == {
		'User|7': 'true'
		'User|8': 'false'
	}
}

fn test_rich_values_are_stored_as_json_and_the_zero_value_is_inactive() {
	button := feature.define[&FlagUser, string]('purchase-button', fn (_ context.Context, user &FlagUser) !string {
		if user.id == 2 {
			return ''
		}
		return 'tart-orange'
	})
	store := feature.new_memory_store()
	client := flag_app([feature.Definition(button)], store)
	ctx := client.context()

	assert feature.of(&FlagUser{ id: 1 }).value(ctx, button)! == 'tart-orange'
	assert !feature.of(&FlagUser{ id: 2 }).active(ctx, button)!
	client.with_header('X-User', '2').get('/features').assert_json(any_map({
		'purchase-button': json2.Any(false)
	}))
	assert stored_values(store, 'purchase-button', ['User|1', 'User|2']) == {
		'User|1': '"tart-orange"'
		'User|2': 'false'
	}
}

struct FlagPlan {
	seats int
}

fn test_a_stored_value_that_no_longer_fits_the_type_is_decided_again() {
	trial := feature.define[&FlagTeam, FlagPlan]('trial', fn (_ context.Context, team &FlagTeam) !FlagPlan {
		return FlagPlan{
			seats: team.seats
		}
	})
	mut store := feature.new_memory_store()
	client := flag_app([feature.Definition(trial)], store)
	store.set(context.background(), 'trial', 'Team|1', '"seafoam-green"')!

	got := feature.of(&FlagTeam{ id: 1, seats: 5 }).value(client.context(), trial)!
	assert got == FlagPlan{
		seats: 5
	}
	assert stored_values(store, 'trial', ['Team|1']) == {
		'Team|1': '{"seats":5}'
	}
}

// ButtonFlag holds a flag for a closure to capture: V's C for a closure
// that captures a generic struct of another module directly is wrong.
struct ButtonFlag {
	flag &feature.Flag[&FlagUser, string] = unsafe { nil }
}

fn test_checks_that_race_for_one_scope_agree_on_the_first_stored_value() {
	mut decided := &FlagCounter{}
	button := feature.define[&FlagUser, string]('purchase-button', fn [mut decided] (_ context.Context, _ &FlagUser) !string {
		return 'color-${decided.add()}'
	})
	store := feature.new_memory_store()
	client := flag_app([feature.Definition(button)], store)

	mut colors := []string{len: 16}
	mut wg := sync.new_waitgroup()
	held := ButtonFlag{button}
	for i in 0 .. 16 {
		wg.add(1)
		spawn fn [client, held, mut colors, mut wg, i] () {
			defer {
				wg.done()
			}
			// Each check has features of its own, as each request does.
			colors[i] = feature.of(&FlagUser{ id: 1 }).value(client.context(), held.flag) or {
				panic(err)
			}
		}()
	}
	wg.wait()
	want := (stored_values(store, 'purchase-button', ['User|1'])['User|1'] or { '' }).trim('"')
	for color in colors {
		assert color == want, 'a check got ${color}, but the store kept ${want}'
	}
}

fn test_a_contexts_features_remember_what_they_read_until_their_values_change() {
	new_api := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, _ &FlagUser) !bool {
		return true
	})
	client := flag_app([feature.Definition(new_api)], feature.new_memory_store())
	ctx := client.context()
	user := &FlagUser{
		id: 1
	}

	assert feature.of(user).active(ctx, new_api)!
	feature.of(user).deactivate(client.context(), new_api)!
	assert feature.of(user).active(ctx, new_api)!, 'a change made in another context reached a context that had already read the value'
	assert !feature.of(user).active(client.context(), new_api)!, 'a new context read the old value'

	feature.of(user).deactivate(ctx, new_api)!
	assert !feature.of(user).active(ctx, new_api)!, "a context didn't see its own change"
}

@[heap]
struct FlagRuns {
mut:
	mu   sync.Mutex
	runs []string
}

fn test_guests_have_a_feature_only_when_it_runs_for_guests() {
	mut ran := &FlagRuns{}
	decide := fn [mut ran] (_ context.Context, user &FlagUser) !bool {
		ran.mu.lock()
		ran.runs << if isnil(user) { 'guest' } else { user.id.str() }
		ran.mu.unlock()
		return isnil(user)
	}
	members := feature.define[&FlagUser, bool]('members_only', decide)
	banner := feature.define[&FlagUser, bool]('holiday_banner', decide).for_guests()
	store := feature.new_memory_store()
	client := flag_app([feature.Definition(members), banner], store)

	for _ in 0 .. 2 {
		client.get('/features').assert_exact_json(any_map({
			'members_only':   json2.Any(false)
			'holiday_banner': json2.Any(true)
		}))
	}
	assert ran.runs == ['guest'], 'the functions ran for ${ran.runs}, want once, for a guest of holiday_banner'
	assert stored_values(store, 'holiday_banner', ['__laravel_null']) == {
		'__laravel_null': 'true'
	}
	if _ := feature.guest[&FlagUser]().activate(client.context(), members) {
		assert false, "activating a feature that doesn't run for guests worked for a guest"
	}
}

@[heap]
struct FlagSwitch {
mut:
	on bool
}

fn test_a_before_hook_wins_without_changing_the_stored_value() {
	mut paused := &FlagSwitch{}
	checkout := feature.define[&FlagUser, bool]('new_checkout', fn (_ context.Context, _ &FlagUser) !bool {
		return true
	}).with_before(fn [paused] (_ context.Context, user &FlagUser) ?bool {
		if !paused.on {
			return none
		}
		return user.staff
	})
	store := feature.new_memory_store()
	client := flag_app([feature.Definition(checkout)], store)

	client.with_header('X-User', '2').get('/features').assert_json(any_map({
		'new_checkout': json2.Any(true)
	}))
	paused.on = true
	client.with_header('X-User', '2').get('/features').assert_json(any_map({
		'new_checkout': json2.Any(false)
	}))
	client.with_header('X-User', '1').get('/features').assert_json(any_map({
		'new_checkout': json2.Any(true)
	}))
	paused.on = false
	client.with_header('X-User', '2').get('/features').assert_json(any_map({
		'new_checkout': json2.Any(true)
	}))
	assert stored_values(store, 'new_checkout', ['User|1', 'User|2']) == {
		'User|2': 'true'
	}
}

fn test_updating_values_for_one_scope_and_for_everyone() {
	mut decided := &FlagCounter{}
	button := feature.define[&FlagUser, string]('purchase-button', fn [mut decided] (_ context.Context, _ &FlagUser) !string {
		decided.add()
		return 'blue-sapphire'
	})
	new_api := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, _ &FlagUser) !bool {
		return false
	})
	store := feature.new_memory_store()
	client := flag_app([feature.Definition(button), new_api], store)
	ctx := client.context()
	one, two := &FlagUser{
		id: 1
	}, &FlagUser{
		id: 2
	}

	feature.of(one).activate_with(ctx, button, 'tart-orange')!
	feature.of(one).activate(ctx, new_api)!
	feature.of(two).deactivate(ctx, button)!
	if _ := feature.of(one).activate_with(ctx, button, '') {
		assert false, 'activate_with stored the zero value, which is inactive'
	}
	client.with_header('X-User', '1').get('/features').assert_json(any_map({
		'purchase-button': json2.Any('tart-orange')
		'new_api':         json2.Any(true)
	}))
	client.with_header('X-User', '2').get('/features').assert_json(any_map({
		'purchase-button': json2.Any(false)
		'new_api':         json2.Any(false)
	}))
	assert decided.count() == 0

	feature.of(one).forget(ctx, button)!
	client.with_header('X-User', '1').get('/features').assert_json_path('purchase-button',
		'blue-sapphire')

	feature.for_everyone().activate_with(ctx, button, 'seafoam-green')!
	feature.for_everyone().deactivate(ctx, new_api)!
	client.with_header('X-User', '1').get('/features').assert_json(any_map({
		'purchase-button': json2.Any('seafoam-green')
		'new_api':         json2.Any(false)
	}))
	client.with_header('X-User', '2').get('/features').assert_json_path('purchase-button',
		'seafoam-green')
	client.with_header('X-User', '3').get('/features').assert_json_path('purchase-button',
		'blue-sapphire')

	feature.for_everyone().forget(ctx, button)!
	assert stored_values(store, 'purchase-button', ['User|1', 'User|2', 'User|3']).len == 0
}

fn test_application_wide_features_have_one_value() {
	maintenance := feature.define[feature.Global, bool]('maintenance_banner', fn (_ context.Context, _ feature.Global) !bool {
		return false
	})
	new_api := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, _ &FlagUser) !bool {
		return true
	})
	store := feature.new_memory_store()
	client := flag_app([feature.Definition(maintenance), new_api], store)
	ctx := client.context()

	feature.activate(ctx, maintenance)!
	assert feature.active(ctx, maintenance)!
	all := feature.all(ctx)!
	assert all.keys() == ['maintenance_banner']
	assert (all['maintenance_banner'] or { jinja.none_value }).is_true()
	assert stored_values(store, 'maintenance_banner', ['__laravel_global']) == {
		'__laravel_global': 'true'
	}
}

// CountingStore counts reads.
@[heap]
struct CountingStore {
mut:
	inner &feature.MemoryStore = feature.new_memory_store()
	reads int
}

fn (mut s CountingStore) get(ctx context.Context, features []string, scopes []string) !map[string]string {
	s.reads++
	return s.inner.get(ctx, features, scopes)
}

fn (mut s CountingStore) add(ctx context.Context, name string, scope string, value string) !(string, bool) {
	return s.inner.add(ctx, name, scope, value)
}

fn (mut s CountingStore) set(ctx context.Context, name string, scope string, value string) ! {
	s.inner.set(ctx, name, scope, value)!
}

fn (mut s CountingStore) update_all(ctx context.Context, name string, value string) ! {
	s.inner.update_all(ctx, name, value)!
}

fn (mut s CountingStore) forget(ctx context.Context, name string, scope string) ! {
	s.inner.forget(ctx, name, scope)!
}

fn (mut s CountingStore) purge(ctx context.Context, names []string) ! {
	s.inner.purge(ctx, names)!
}

fn (mut s CountingStore) names(ctx context.Context) ![]string {
	return s.inner.names(ctx)
}

fn test_load_reads_many_scopes_at_once_and_all_reads_every_feature_at_once() {
	billing := feature.define[&FlagTeam, bool]('billing_v2', fn (_ context.Context, team &FlagTeam) !bool {
		return team.seats >= 50
	})
	reports := feature.define[&FlagTeam, bool]('reports', fn (_ context.Context, _ &FlagTeam) !bool {
		return true
	})
	mut store := &CountingStore{}
	client := flag_app([feature.Definition(billing), reports], store)
	ctx := client.context()
	teams := [&FlagTeam{
		id:    1
		seats: 80
	}, &FlagTeam{
		id:    2
		seats: 3
	}, &FlagTeam{
		id:    3
		seats: 50
	}]

	feature.load(ctx, billing, teams)!
	mut got := []bool{}
	for team in teams {
		got << feature.of(team).active(ctx, billing)!
	}
	assert got == [true, false, true]
	assert store.reads == 1, 'load and the checks read the store ${store.reads} times, want 1'

	store.reads = 0
	all := feature.of(teams[1]).all(client.context())!
	assert !(all['billing_v2'] or { jinja.none_value }).is_true()
	assert (all['reports'] or { jinja.none_value }).is_true()
	assert all.len == 2
	assert store.reads == 1, 'all read the store ${store.reads} times, want 1'
}

fn test_load_stores_only_undecided_scopes_including_guests() {
	billing := feature.define[&FlagTeam, bool]('billing', fn (_ context.Context, team &FlagTeam) !bool {
		return isnil(team)
	}).for_guests().with_before(fn (_ context.Context, team &FlagTeam) ?bool {
		if !isnil(team) && team.id == 1 {
			return true
		}
		return none
	})
	store := feature.new_memory_store()
	ctx := flag_app([feature.Definition(billing)], store).context()
	guest := unsafe { &FlagTeam(nil) }
	feature.load(ctx, billing, [guest, &FlagTeam{
		id: 1
	}, &FlagTeam{
		id: 2
	}])!
	assert stored_values(store, 'billing', ['__laravel_null', 'Team|1', 'Team|2']) == {
		'__laravel_null': 'true'
		'Team|2':         'false'
	}
}

fn test_require_feature_keeps_requests_without_the_feature_out() {
	staff_only := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, user &FlagUser) !bool {
		return user.staff
	})
	maintenance := feature.define[feature.Global, bool]('maintenance', fn (_ context.Context, _ feature.Global) !bool {
		return false
	})
	// The middleware is made outside the routes' closure: V's C for a
	// closure that captures a generic struct of another module names the
	// type without its module.
	servers := web.Middleware(middleware.require_feature(staff_only).for_scope(flag_request_user))
	billing := web.Middleware(middleware.require_feature(staff_only).for_scope(flag_request_user).or_else(fn (mut r web.Request) web.Response {
		return web.redirect('/upgrade')
	}))
	down := web.Middleware(middleware.require_feature(maintenance))
	client := new(laravel.Options{
		root:     '/nonexistent-laravel-root'
		env:      {
			'APP_ENV':   'testing'
			'APP_DEBUG': 'true'
		}
		features: [feature.Definition(staff_only), maintenance]
		routes:   laravel.Routes{
			web: fn [servers, billing, down] (mut route routing.Router, _ &config.Config) {
				ok := fn (mut r web.Request) web.Response {
					return web.text('servers')
				}
				route.get('/servers', ok).middleware(servers)
				route.get('/billing', ok).middleware(billing)
				route.get('/maintenance', ok).middleware(down)
			}
		}
	})

	client.with_header('X-User', '1').get('/servers').assert_ok().assert_see('servers')
	client.with_header('X-User', '2').get_json('/servers').assert_status(400).assert_json_path('message',
		"The new_api feature isn't active.")
	client.get('/servers').assert_status(400)
	client.with_header('X-User', '2').get('/billing').assert_redirect('/upgrade')
	client.get('/maintenance').assert_status(400)

	feature.activate(client.context(), maintenance)!
	client.get('/maintenance').assert_ok()
}

fn test_fakes_pin_values_without_the_store() {
	mut decided := &FlagCounter{}
	new_api := feature.define[&FlagUser, bool]('new_api', fn [mut decided] (_ context.Context, _ &FlagUser) !bool {
		decided.add()
		return false
	})
	button := feature.define[&FlagUser, string]('purchase-button', fn [mut decided] (_ context.Context, _ &FlagUser) !string {
		decided.add()
		return ''
	})
	store := feature.new_memory_store()
	client := flag_app([feature.Definition(new_api), button], store)
	feature.fake(client.context(), button, 'tart-orange')
	feature.fake_using(client.context(), new_api, fn (user &FlagUser) bool {
		return user.id == 1
	})
	feature.load(client.context(), new_api, [&FlagUser{
		id: 1
	}])!

	client.with_header('X-User', '1').get('/features').assert_json(any_map({
		'new_api':         json2.Any(true)
		'purchase-button': json2.Any('tart-orange')
	}))
	client.with_header('X-User', '2').get('/features').assert_json(any_map({
		'new_api':         json2.Any(false)
		'purchase-button': json2.Any('tart-orange')
	}))
	client.get('/features').assert_json(any_map({
		'new_api':         json2.Any(false)
		'purchase-button': json2.Any('tart-orange')
	}))
	assert decided.count() == 0, 'faked features were decided ${decided.count()} times'
	assert stored_values(store, 'new_api', ['User|1', 'User|2']).len == 0
}

fn test_features_found_by_name_take_values_that_fit_their_type() {
	button := feature.define[&FlagUser, string]('purchase-button', fn (_ context.Context, _ &FlagUser) !string {
		return ''
	})
	billing := feature.define[&FlagTeam, bool]('billing_v2', fn (_ context.Context, _ &FlagTeam) !bool {
		return false
	})
	client := flag_app([feature.Definition(button), billing], feature.new_memory_store())
	ctx := client.context()
	features := feature.of(&FlagUser{ id: 1 })

	flag := feature.find(ctx, 'purchase-button') or { panic("find didn't find purchase-button") }
	features.set(ctx, flag, '"seafoam-green"')!
	assert features.value_of(ctx, flag)!.as_str() or { '' } == 'seafoam-green'

	if _ := features.set(ctx, flag, '42') {
		assert false, 'set(42) worked for a string feature'
	} else {
		assert err is feature.ValueError && err.code() == 422, err.msg()
	}
	features.set(ctx, flag, 'false')!
	assert !features.value_of(ctx, flag)!.is_true()

	team := feature.find(ctx, 'billing_v2') or { panic("find didn't find billing_v2") }
	if _ := features.set(ctx, team, 'true') {
		assert false, 'set changed a team feature for a user'
	}
	assert feature.find(ctx, 'purchase_button') == none
}

fn test_feature_purge_deletes_stored_values_by_name() {
	new_api := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, _ &FlagUser) !bool {
		return true
	})
	button := feature.define[&FlagUser, string]('purchase-button', fn (_ context.Context, _ &FlagUser) !string {
		return 'tart-orange'
	})
	mut store := feature.new_memory_store()
	client := flag_app([feature.Definition(new_api), button], store)
	ctx := context.background()
	fill := fn [mut store, ctx] () {
		for name in ['new_api', 'purchase-button', 'removed_flag'] {
			store.set(ctx, name, 'User|1', 'true') or { panic(err) }
		}
	}
	names := fn [mut store, ctx] () []string {
		mut got := store.names(ctx) or { panic(err) }
		got.sort()
		return got
	}

	fill()
	client.command('feature:purge new-api purchase-button').assert_successful().assert_error_output_contains("Feature `new-api` isn't defined or stored. Did you mean `new_api`?").assert_error_output_contains('Feature `purchase-button` purged.')
	assert names() == ['new_api', 'removed_flag']

	fill()
	client.command('feature:purge --except-defined').assert_successful().assert_error_output_contains('Feature `removed_flag` purged.')
	assert names() == ['new_api', 'purchase-button']

	fill()
	client.command('feature:purge --except=new_api').assert_successful().assert_error_output_contains('2 features purged.')
	assert names() == ['new_api']

	client.command('feature:purge --except=new_api').assert_successful().assert_error_output_contains('No features to purge.')
}

fn test_feature_purge_keeps_a_packages_features() {
	new_api := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, _ &FlagUser) !bool {
		return true
	})
	billing_v2 := feature.define[&FlagUser, bool]('billing_v2', fn (_ context.Context, _ &FlagUser) !bool {
		return true
	})
	mut store := feature.new_memory_store()
	billing_def := feature.Definition(billing_v2)
	client := new(laravel.Options{
		...flag_options([feature.Definition(new_api)], store)
		providers: [
			laravel.ServiceProvider{
				name:     'flags'
				register: fn [billing_def] (mut app laravel.Registrar) {
					app.features(billing_def)
				}
			},
		]
	})
	for name in ['new_api', 'billing_v2', 'removed_flag'] {
		store.set(context.background(), name, 'User|1', 'true')!
	}
	client.command('feature:purge --except-defined').assert_successful()
	mut names := store.names(context.background())!
	names.sort()
	assert names == ['billing_v2', 'new_api']
}

fn test_an_applications_features_need_unique_names_and_a_known_store() {
	first := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, _ &FlagUser) !bool {
		return true
	})
	second := feature.define[&FlagTeam, bool]('new_api', fn (_ context.Context, _ &FlagTeam) !bool {
		return true
	})
	try_new(laravel.Options{
		root:     '/nonexistent-laravel-root'
		env:      {
			'APP_ENV': 'testing'
		}
		features: [feature.Definition(first), second]
	}, Setup{}) or {
		assert err.msg().contains('two features are named new_api'), err.msg()
	}
	for store, want in {
		'redis':    'FEATURE_STORE is set to "redis", which isn\'t a feature store: use database, or memory'
		'database': 'the application has no database'
	} {
		try_new(laravel.Options{
			root: '/nonexistent-laravel-root'
			env:  {
				'APP_ENV':       'testing'
				'FEATURE_STORE': store
			}
		}, Setup{}) or {
			assert err.msg().contains(want), err.msg()
			continue
		}
		assert false, 'the application started with FEATURE_STORE=${store}'
	}
}

// LaunchCommand ends maintenance and reports the new API.
struct LaunchCommand {
	maintenance &feature.Flag[feature.Global, bool] = unsafe { nil }
	new_api     &feature.Flag[&FlagUser, bool]       = unsafe { nil }
}

fn (l LaunchCommand) name() string {
	return 'features:launch'
}

fn (l LaunchCommand) description() string {
	return 'End maintenance and report the new API'
}

fn (l LaunchCommand) run(ctx context.Context, mut c console.Console) ! {
	feature.deactivate(ctx, l.maintenance)!
	active := feature.of(&FlagUser{ id: 7 }).active(ctx, l.new_api)!
	c.line('new_api: ${active}')
}

fn test_features_are_reached_from_a_command_and_a_tests_context() {
	maintenance := feature.define[feature.Global, bool]('maintenance_banner', fn (_ context.Context, _ feature.Global) !bool {
		return true
	})
	new_api := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, _ &FlagUser) !bool {
		return false
	})
	store := feature.new_memory_store()
	client := new(laravel.Options{
		...flag_options([feature.Definition(maintenance), new_api], store)
		commands: [console.Command(LaunchCommand{maintenance, new_api})]
	})
	feature.fake(client.context(), new_api, true)

	client.command('features:launch').assert_successful().assert_output_contains('new_api: true')
	assert !feature.active(client.context(), maintenance)!
	assert stored_values(store, 'maintenance_banner', ['__laravel_global']) == {
		'__laravel_global': 'false'
	}
	assert stored_values(store, 'new_api', ['User|7']).len == 0
}

fn test_the_view_helper_reads_the_applications_feature() {
	maintenance := feature.define[feature.Global, bool]('maintenance_banner', fn (_ context.Context, _ feature.Global) !bool {
		return true
	})
	color := feature.define[feature.Global, string]('banner_color', fn (_ context.Context, _ feature.Global) !string {
		return 'tart-orange'
	})
	client := new(laravel.Options{
		...flag_options([feature.Definition(maintenance), color], feature.new_memory_store())
		views:  {
			'banner.html': '{% if feature("maintenance_banner") %}down for maintenance in {{ feature("banner_color") }}{% endif %}'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/banner', fn (mut r web.Request) web.Response {
					return web.view('banner', web.nothing)
				})
			}
		}
	})
	client.get('/banner').assert_ok().assert_see('down for maintenance in tart-orange')
}

struct FlagAuthUser {
pub mut:
	id             i64
	email          string
	password       string
	remember_token ?string
	admin          bool
}

fn (u &FlagAuthUser) feature_scope() string {
	return feature.key_of('User', u.id)
}

struct FlagAccounts {}

fn flag_account(id string) ?FlagAuthUser {
	return match id {
		'1' { FlagAuthUser{
				id:    1
				email: 'admin@example.com'
				admin: true
			} }
		'2' { FlagAuthUser{
				id:    2
				email: 'member@example.com'
			} }
		else { none }
	}
}

fn (a FlagAccounts) find(_ context.Context, id string) !(FlagAuthUser, bool) {
	u := flag_account(id) or { return FlagAuthUser{}, false }
	return u, true
}

fn (a FlagAccounts) find_for_login(_ context.Context, _ string) !(FlagAuthUser, bool) {
	return FlagAuthUser{}, false
}

fn (a FlagAccounts) update_password(_ context.Context, mut _ FlagAuthUser, _ string) ! {}

fn (a FlagAccounts) update_remember_token(_ context.Context, mut _ FlagAuthUser, _ string) ! {}

fn test_require_feature_and_the_view_helper_check_the_logged_in_user() {
	global_flag := feature.define[feature.Global, bool]('default-scope-global', fn (_ context.Context, _ feature.Global) !bool {
		return true
	})
	user_flag := feature.define[&FlagAuthUser, bool]('default-scope-beta', fn (_ context.Context, u &FlagAuthUser) !bool {
		return !isnil(u) && u.admin
	}).for_guests()
	global_ok := web.Middleware(middleware.require_feature(global_flag))
	beta := web.Middleware(middleware.require_feature(user_flag).or_else(fn (mut r web.Request) web.Response {
		return web.redirect('/upgrade')
	}))
	client := new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		env:        {
			'APP_ENV': 'testing'
		}
		features:   [feature.Definition(global_flag), user_flag]
		users:      [laravel.users[FlagAuthUser](FlagAccounts{})]
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(auth.Session[FlagAuthUser]{})
		}
		views:      {
			'beta.html': '{% if feature("default-scope-beta") %}beta for you{% else %}no beta{% endif %}'
		}
		routes:     laravel.Routes{
			web: fn [global_ok, beta] (mut route routing.Router, _ &config.Config) {
				route.get('/global-feature', fn (mut r web.Request) web.Response {
					return web.text('global-ok')
				}).middleware(global_ok)
				route.get('/beta', fn (mut r web.Request) web.Response {
					return web.text('beta-ok')
				}).middleware(beta)
				route.get('/beta-page', fn (mut r web.Request) web.Response {
					return web.view('beta', web.nothing)
				})
			}
		}
	})
	admin := flag_account('1') or { panic('no admin') }
	member := flag_account('2') or { panic('no member') }

	client.get('/global-feature').assert_ok().assert_see('global-ok')
	client.get('/beta').assert_redirect('/upgrade')
	client.acting_as(member).get('/beta').assert_redirect('/upgrade')
	client.acting_as(admin).get('/beta').assert_ok().assert_see('beta-ok')

	client.get('/beta-page').assert_see('no beta')
	client.acting_as(member).get('/beta-page').assert_see('no beta')
	client.acting_as(admin).get('/beta-page').assert_see('beta for you')
}

fn test_require_feature_needs_a_scope_for_a_scoped_feature() {
	staff_only := feature.define[&FlagUser, bool]('new_api', fn (_ context.Context, _ &FlagUser) !bool {
		return true
	})
	servers := web.Middleware(middleware.require_feature(staff_only))
	client := new(laravel.Options{
		root:     '/nonexistent-laravel-root'
		env:      {
			'APP_ENV': 'testing'
		}
		features: [feature.Definition(staff_only)]
		routes:   laravel.Routes{
			web: fn [servers] (mut route routing.Router, _ &config.Config) {
				route.get('/servers', fn (mut r web.Request) web.Response {
					return web.text('ok')
				}).middleware(servers)
			}
		}
	})
	client.get('/servers').assert_status(500)
}
