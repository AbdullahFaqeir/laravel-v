module seeders

import context
import time
import laravel
import laravel.db

// all lists the seeders that `db:seed` runs, in order.
pub const all = [
	laravel.Seeder{
		name: 'users'
		run:  users
	},
]

fn users(ctx context.Context) ! {
	now := time.utc()
	// insert_or_ignore skips a user who is already there, so you can run
	// this seeder again.
	db.table('users').insert_or_ignore(ctx, [
		{
			'name':       'Test User'
			'email':      'test@example.com'
			'password':   ''
			'created_at': now
			'updated_at': now
		},
	])!
}
