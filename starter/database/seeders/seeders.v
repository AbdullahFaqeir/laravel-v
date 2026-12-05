module seeders

import context
import laravel
import laravel.db
import database.factories
import models

// all lists the seeders that `db:seed` runs, in order.
pub const all = [
	laravel.Seeder{
		name: 'users'
		run:  users
	},
]

fn users(ctx context.Context) ! {
	// factories.user().create_many(ctx, 10)!

	// The test user is made once, so you can run this seeder again.
	if db.table('users').where_eq('email', 'test@example.com').exists(ctx)! {
		return
	}
	factories.user().create_with(ctx, [fn (mut user models.User) {
		user.name = 'Test User'
		user.email = 'test@example.com'
	}])!
}
