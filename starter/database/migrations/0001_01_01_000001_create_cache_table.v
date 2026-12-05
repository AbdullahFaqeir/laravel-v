module migrations

import context
import laravel.cache

fn create_cache_table(ctx context.Context) ! {
	cache.create_tables(ctx)!
}
