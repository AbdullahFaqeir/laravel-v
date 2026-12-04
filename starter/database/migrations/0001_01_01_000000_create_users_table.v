module migrations

import context
import laravel.schema

fn create_users_table(ctx context.Context) ! {
	schema.create(ctx, 'users', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.string('email').unique()
		table.timestamp('email_verified_at').nullable()
		table.string('password')
		table.remember_token()
		table.timestamps()
	})!
}
