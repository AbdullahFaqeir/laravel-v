module cache

import context
import laravel.foundation
import laravel.schema

// create_tables creates the cache and cache_locks tables of the database
// cache store. List it in database/migrations:
//
//	db.migration('0001_01_01_000001_create_cache_table', cache.create_tables)
//
// The tables are named by DB_CACHE_TABLE and DB_CACHE_LOCK_TABLE when they
// are set.
pub fn create_tables(ctx context.Context) ! {
	mut values_table, mut locks_table := 'cache', 'cache_locks'
	if app := foundation.app_from(ctx) {
		if app.config.cache.table != '' {
			values_table = app.config.cache.table
		}
		if app.config.cache.lock_table != '' {
			locks_table = app.config.cache.lock_table
		}
	}
	schema.create(ctx, values_table, fn (mut table schema.Blueprint) {
		table.string('key').primary()
		table.medium_text('value')
		table.timestamp('expiration').index()
	})!
	schema.create(ctx, locks_table, fn (mut table schema.Blueprint) {
		table.string('key').primary()
		table.string('owner')
		table.timestamp('expiration').index()
	})!
}
