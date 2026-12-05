module migrations

import laravel.db

// all lists the migrations, which is how the application finds them.
// `make:migration` adds each new migration here.
pub const all = [
	db.Migration{
		name: '0001_01_01_000000_create_users_table'
		run:  create_users_table
	},
	db.Migration{
		name: '0001_01_01_000001_create_cache_table'
		run:  create_cache_table
	},
	db.Migration{
		name: '0001_01_01_000002_create_jobs_table'
		run:  create_jobs_table
	},
]
