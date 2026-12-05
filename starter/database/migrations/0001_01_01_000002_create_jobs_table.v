module migrations

import context
import laravel.queue

fn create_jobs_table(ctx context.Context) ! {
	queue.create_tables(ctx)!
}
