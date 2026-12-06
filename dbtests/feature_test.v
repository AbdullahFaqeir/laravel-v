module main

import context
import os
import sync
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.feature
import laravel.schema

// The Go port's feature/store_test.go: each test runs on a memory store,
// and on a database store on SQLite and on each server whose URL is set,
// in the table the guide's migration creates.

struct FeatureDatabase {
	name string
	url  string
}

fn feature_databases() []FeatureDatabase {
	return [FeatureDatabase{'sqlite', 'sqlite::memory:'},
		FeatureDatabase{'postgres', os.getenv('LARAVEL_TEST_POSTGRES_URL')},
		FeatureDatabase{'mysql', os.getenv('LARAVEL_TEST_MYSQL_URL')},
		FeatureDatabase{'mariadb', os.getenv('LARAVEL_TEST_MARIADB_URL')}]
}

fn open_feature_database(url string) !context.Context {
	database := db.open(
		drivers:     [sqlite.driver, postgres.driver, mysql.driver]
		connections: {
			'default': db.Connection{
				url: url
			}
		}
	)!
	ctx := db.with_database(context.background(), database)
	schema.drop_if_exists(ctx, 'featuretest_features')!
	schema.create(ctx, 'featuretest_features', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.string('scope')
		table.text('value')
		table.timestamps()
		table.unique('name', 'scope')
	})!
	return ctx
}

type FeatureStoreTest = fn (ctx context.Context, mut store feature.Store) !

fn each_feature_store(test FeatureStoreTest) ! {
	mut memory := feature.Store(feature.new_memory_store())
	test(context.background(), mut memory) or { return error('memory: ${err.msg()}') }
	for d in feature_databases() {
		if d.url == '' {
			continue
		}
		ctx := open_feature_database(d.url)!
		mut store := feature.Store(feature.new_database_store('', 'featuretest_features'))
		test(ctx, mut store) or { return error('${d.name}: ${err.msg()}') }
	}
}

fn test_the_first_add_wins_and_later_adds_return_it() {
	each_feature_store(fn (ctx context.Context, mut store feature.Store) ! {
		mut wg := sync.new_waitgroup()
		mut earlier := []string{len: 8}
		mut added := []bool{len: 8}
		mut failed := []string{}
		mut mu := sync.new_mutex()
		for i in 0 .. 8 {
			wg.add(1)
			spawn fn [mut store, ctx, mut earlier, mut added, mut wg, mut failed, mut mu, i] () {
				defer {
					wg.done()
				}
				value, ok := store.add(ctx, 'new_api', 'User|1', '"color-${rune(`a` + i)}"') or {
					mu.lock()
					failed << err.msg()
					mu.unlock()
					return
				}
				earlier[i] = value
				added[i] = ok
			}()
		}
		wg.wait()
		if failed.len > 0 {
			return error(failed[0])
		}
		stored := store.get(ctx, ['new_api'], ['User|1'])!
		kept := stored[feature.pair('new_api', 'User|1')] or { '' }
		if added.filter(it).len != 1 {
			return error('${added.filter(it).len} adds stored their value, want 1')
		}
		for i, value in earlier {
			if !added[i] && value != kept {
				return error('add returned ${value}, but the store kept ${kept}')
			}
		}
	})!
}

fn test_stores_read_write_and_delete_by_feature_and_scope() {
	each_feature_store(fn (ctx context.Context, mut store feature.Store) ! {
		store.set(ctx, 'new_api', 'User|1', 'true')!
		store.set(ctx, 'new_api', 'User|2', 'false')!
		store.set(ctx, 'new_api', 'User|1', '"replaced"')!
		store.set(ctx, 'purchase-button', 'User|1', '"tart-orange"')!
		store.set(ctx, 'billing_v2', 'Team|1', 'true')!
		got := store.get(ctx, ['new_api', 'purchase-button'], ['User|1', 'User|2', 'User|3'])!
		want := {
			feature.pair('new_api', 'User|1'):         '"replaced"'
			feature.pair('new_api', 'User|2'):         'false'
			feature.pair('purchase-button', 'User|1'): '"tart-orange"'
		}
		if got != want {
			return error('get returned ${got}, want ${want}')
		}
		store.update_all(ctx, 'new_api', 'true')!
		store.forget(ctx, 'purchase-button', 'User|1')!
		after := store.get(ctx, ['new_api', 'purchase-button'], ['User|1', 'User|2', 'User|3'])!
		if after != {
			feature.pair('new_api', 'User|1'): 'true'
			feature.pair('new_api', 'User|2'): 'true'
		} {
			return error('after update_all and forget, get returned ${after}')
		}
		mut names := store.names(ctx)!
		names.sort()
		if names != ['billing_v2', 'new_api'] {
			return error('names returned ${names}')
		}
		store.purge(ctx, [])!
		store.purge(ctx, ['new_api'])!
		left := store.names(ctx)!
		if left != ['billing_v2'] {
			return error('names after purge returned ${left}')
		}
	})!
}

fn test_database_store_writes_join_the_callers_transaction() {
	for d in feature_databases() {
		if d.url == '' {
			continue
		}
		ctx := open_feature_database(d.url)!
		mut store := feature.Store(feature.new_database_store('', 'featuretest_features'))
		db.transaction(ctx, fn [mut store] (tx context.Context) ! {
			db.table('featuretest_features').insert(tx, db.row({
				'name':  db.Value('billing_v2')
				'scope': 'Team|1'
				'value': 'true'
			}))!
			store.add(tx, 'new_api', 'User|1', 'true')!
			return error('rolled back')
		}) or { assert err.msg() == 'rolled back', '${d.name}: ${err.msg()}' }
		stored := store.get(ctx, ['new_api'], ['User|1'])!
		assert stored.len == 0, '${d.name}: the value outlived the rolled back transaction: ${stored}'
	}
}
