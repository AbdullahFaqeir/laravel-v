module feature

import context
import laravel.foundation
import laravel.schema

// create_table creates the database store's table: features, or the one
// DB_FEATURE_TABLE names. List it in database/migrations:
//
//	db.migration('2026_01_01_000000_create_features_table', feature.create_table)
pub fn create_table(ctx context.Context) ! {
	mut name := 'features'
	if app := foundation.app_from(ctx) {
		if app.config.features.table != '' {
			name = app.config.features.table
		}
	}
	schema.create(ctx, name, fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.string('scope')
		table.text('value')
		table.timestamps()
		table.unique('name', 'scope')
	})!
}
