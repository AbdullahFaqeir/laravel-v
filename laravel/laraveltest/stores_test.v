// Session stores and the query listener an application or a provider
// adds, as the Go port's tests of Options.SessionStores, a package's
// SessionStore and Options.QueryListener check them.
module laraveltest

import context
import time
import laravel
import laravel.config
import laravel.db
import laravel.db.sqlite
import laravel.schema
import laravel.routing
import laravel.session
import laravel.web

const stores_test_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='

// CountingStore is a session store that counts its writes.
@[heap]
struct CountingStore {
mut:
	inner  &session.MemoryStore = session.new_memory_store(time.hour)
	writes int
}

fn (mut s CountingStore) read(ctx context.Context, id string) !string {
	return s.inner.read(ctx, id)
}

fn (mut s CountingStore) write(ctx context.Context, id string, payload string, w session.Write) ! {
	s.writes++
	s.inner.write(ctx, id, payload, w)!
}

fn (mut s CountingStore) destroy(ctx context.Context, id string) ! {
	s.inner.destroy(ctx, id)!
}

fn counter_routes(mut route routing.Router, _ &config.Config) {
	route.get('/count', fn (mut r web.Request) web.Response {
		mut s := r.session()
		n := session.value[int](mut s, 'count') or { 0 } + 1
		session.put(mut s, 'count', n)
		return web.text('count=${n}')
	})
}

fn test_an_applications_session_store_is_one_session_driver_can_name() {
	mut store := &CountingStore{}
	c := new(laravel.Options{
		root:           '/nonexistent-laravel-root'
		env:            {
			'APP_KEY':        stores_test_key
			'SESSION_DRIVER': 'custom'
		}
		session_stores: {
			'custom': session.Store(store)
		}
		routes:         laravel.Routes{
			web: counter_routes
		}
	}, Setup{})

	c.get('/count').assert_see('count=1')
	c.get('/count').assert_see('count=2')
	assert store.writes == 2
}

fn startup_problem(opts laravel.Options) string {
	laravel.new(opts) or { return err.msg() }
	return ''
}

fn session_package(name string, store_name string, store session.Store) laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     name
		register: fn [store_name, store] (mut app laravel.Registrar) {
			app.session_store(store_name, store)
		}
	}
}

fn test_a_providers_session_store_and_its_mistakes() {
	mut store := &CountingStore{}
	c := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_KEY':        stores_test_key
			'SESSION_DRIVER': 'vault'
		}
		providers: [session_package('vault', 'vault', session.Store(store))]
		routes:    laravel.Routes{
			web: counter_routes
		}
	}, Setup{})
	c.get('/count').assert_see('count=1')
	assert store.writes == 1

	// The application's store of the same name replaces the package's.
	mut own := &CountingStore{}
	replaced := new(laravel.Options{
		root:           '/nonexistent-laravel-root'
		env:            {
			'APP_KEY':        stores_test_key
			'SESSION_DRIVER': 'vault'
		}
		providers:      [session_package('vault', 'vault', session.Store(store))]
		session_stores: {
			'vault': session.Store(own)
		}
		routes:         laravel.Routes{
			web: counter_routes
		}
	}, Setup{})
	replaced.get('/count').assert_see('count=1')
	assert own.writes == 1 && store.writes == 1

	assert startup_problem(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: [session_package('vault', 'file', session.Store(store))]
	}).contains('the session store name "file" is Laravel\'s')
	assert startup_problem(laravel.Options{
		root:      '/nonexistent-laravel-root'
		providers: [session_package('vault', 'vault', session.Store(store)),
			session_package('other', 'vault', session.Store(own))]
	}).contains('the provider `other`: the session store vault is already taken by another package')
}

@[heap]
struct Inserts {
mut:
	count int
}

fn test_refresh_database_calls_the_query_listener() {
	mut inserts := &Inserts{}
	c := new(laravel.Options{
		root:           '/nonexistent-laravel-root'
		drivers:        [sqlite.driver]
		migrations:     [
			db.Migration{
				name: '2026_01_01_000000_create_laraveltest_flights_table'
				run:  fn (ctx context.Context) ! {
					schema.create(ctx, 'laraveltest_flights', fn (mut table schema.Blueprint) {
						table.id()
						table.string('name').unique()
					})!
				}
			},
		]
		query_listener: fn [mut inserts] (_ context.Context, q db.ExecutedQuery) {
			if q.statement.starts_with('insert into') && q.statement.contains('laraveltest_flights') {
				inserts.count++
			}
		}
		routes:         laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.post('/flights', fn (mut r web.Request) web.Response {
					db.exec(r, 'insert into laraveltest_flights (name) values (?)', r.input('name')) or {
						return web.fail(err)
					}
					return web.no_content()
				})
			}
		}
	}, refresh_database: true)

	c.post('/api/flights', {
		'name': 'LAX'
	}).assert_no_content()
	assert inserts.count == 1, 'the query listener saw ${inserts.count} inserts, want 1'
}
