module queue

import context
import laravel.foundation
import laravel.schema

// create_tables makes the tables of the database connection's jobs, of
// failed jobs and of batches, for a migration:
//
//	db.migration('0001_01_01_000002_create_jobs_table', queue.create_tables)
//
// The tables are jobs, failed_jobs, job_batches and job_batch_jobs, or
// those config.queue names.
pub fn create_tables(ctx context.Context) ! {
	mut jobs_table, mut failed_table := 'jobs', 'failed_jobs'
	mut batches_table, mut batch_jobs_table := 'job_batches', 'job_batch_jobs'
	if app := foundation.app_from(ctx) {
		if conn := app.config.queue.connections['database'] {
			jobs_table = first(conn.table, jobs_table)
		}
		failed_table = first(app.config.queue.failed.table, failed_table)
		batches_table = first(app.config.queue.batches.table, batches_table)
		batch_jobs_table = first(app.config.queue.batches.jobs_table, batch_jobs_table)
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
	schema.create(ctx, batches_table, fn (mut table schema.Blueprint) {
		table.string('id').length(36).primary()
		table.string('name').nullable()
		table.integer('total_jobs')
		table.integer('pending_jobs')
		table.integer('failed_jobs')
		table.long_text('options')
		table.timestamp('created_at')
		table.timestamp('cancelled_at').nullable()
		table.timestamp('finished_at').nullable()
	})!
	schema.create(ctx, batch_jobs_table, fn (mut table schema.Blueprint) {
		table.string('batch_id').length(36)
		table.string('job_id').length(36)
		table.string('status').length(16)
		table.primary('batch_id', 'job_id')
	})!
}
