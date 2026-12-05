module queue

import context
import laravel.foundation
import laravel.schema

// create_tables makes the tables of the database connection's jobs and of
// failed jobs, for a migration:
//
//	db.migration('0001_01_01_000002_create_jobs_table', queue.create_tables)
//
// The tables are jobs and failed_jobs, or those config.queue names.
pub fn create_tables(ctx context.Context) ! {
	mut jobs_table, mut failed_table := 'jobs', 'failed_jobs'
	if app := foundation.app_from(ctx) {
		if conn := app.config.queue.connections['database'] {
			jobs_table = first(conn.table, jobs_table)
		}
		failed_table = first(app.config.queue.failed.table, failed_table)
	}
	schema.create(ctx, jobs_table, fn (mut table schema.Blueprint) {
		table.id()
		table.string('queue')
		table.long_text('payload')
		table.integer('attempts').default(0)
		table.timestamp('reserved_at').nullable()
		table.timestamp('available_at')
		table.timestamp('created_at')
		table.index('queue', 'id')
	})!
	schema.create(ctx, failed_table, fn (mut table schema.Blueprint) {
		table.id()
		table.string('job_id').length(36).unique()
		table.string('connection')
		table.string('queue')
		table.long_text('payload')
		table.long_text('error')
		table.timestamp('failed_at')
		table.index('connection', 'queue', 'failed_at')
	})!
}
