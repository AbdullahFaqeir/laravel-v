module queue

import context
import time
import laravel.date
import laravel.db

// FailedJobs keeps the jobs that failed for good in a database table, so
// queue:retry can run them again: columns id, job_id, connection, queue,
// payload, error and failed_at, which create_tables makes.
@[heap]
pub struct FailedJobs {
	connection string
	table      string
}

// new_failed_jobs keeps failed jobs in table on a database connection, ''
// for the default one, through its writer.
pub fn new_failed_jobs(connection string, table string) &FailedJobs {
	return &FailedJobs{
		connection: connection
		table:      table
	}
}

fn (f &FailedJobs) on(ctx context.Context) context.Context {
	cctx := if f.connection == '' { ctx } else { db.connection(ctx, f.connection) }
	return db.writer(cctx)
}

// FailedJob is a job that failed for good.
pub struct FailedJob {
pub:
	id         string
	connection string
	queue      string
	payload    string
	error      string
	failed_at  time.Time
}

// name is the job's name, from its payload.
pub fn (j FailedJob) name() string {
	name, _ := stored_name(j.payload)
	return name
}

struct FailedRow {
	job_id     string
	connection string
	queue      string
	payload    string
	error      string
	failed_at  time.Time
}

fn (r FailedRow) job() FailedJob {
	return FailedJob{
		id:         r.job_id
		connection: r.connection
		queue:      r.queue
		payload:    r.payload
		error:      r.error
		failed_at:  r.failed_at
	}
}

const failed_columns = ['job_id', 'connection', 'queue', 'payload', 'error', 'failed_at']

fn (mut f FailedJobs) record(ctx context.Context, job FailedJob) ! {
	f.forget(ctx, job.id)!
	db.table(f.table).insert(f.on(ctx), {
		'job_id':     db.Value(job.id)
		'connection': db.Value(job.connection)
		'queue':      db.Value(job.queue)
		'payload':    db.Value(job.payload)
		'error':      db.Value(job.error)
		'failed_at':  db.Value(job.failed_at)
	})!
}

// all returns every failed job, the latest first.
pub fn (f &FailedJobs) all(ctx context.Context) ![]FailedJob {
	rows := db.table(f.table).select(...failed_columns).order_by_desc('id').get[FailedRow](f.on(ctx))!
	return rows.map(it.job())
}

// find returns the failed job with an ID, and false when there is none.
pub fn (f &FailedJobs) find(ctx context.Context, id string) !(FailedJob, bool) {
	rows := db.table(f.table).select(...failed_columns).where('job_id', '=', id).get[FailedRow](f.on(ctx))!
	if rows.len == 0 {
		return FailedJob{}, false
	}
	return rows[0].job(), true
}

// forget deletes a failed job, and reports whether there was one.
pub fn (f &FailedJobs) forget(ctx context.Context, id string) !bool {
	deleted := db.table(f.table).where('job_id', '=', id).delete(f.on(ctx))!
	return deleted > 0
}

// flush deletes the jobs that failed before a time, or every one, and
// returns how many it deleted.
pub fn (f &FailedJobs) flush(ctx context.Context, before ?time.Time) !i64 {
	mut q := db.table(f.table)
	if t := before {
		q = q.where('failed_at', '<', db.Value(t))
	}
	return q.delete(f.on(ctx))
}

// retry runs a failed job again: queues it on its connection and queue,
// or runs it on a sync connection, and forgets it once it's queued.
pub fn (q Queue) retry(ctx context.Context, job FailedJob) ! {
	conn := q.shared.connections[job.connection] or {
		return error("queue: the job's connection ${job.connection} isn't a queue connection anymore")
	}
	mut p := decode_payload(job.payload)!
	p.dispatched_at = date.now(ctx).unix()
	data := p.encode()!
	mut driver := conn.driver
	if mut driver is SyncDriver {
		q.run_once(ctx, Routed{
			p:          p
			options:    q.options(p.job, p.data)
			connection: job.connection
			queue:      job.queue
		})!
	} else {
		driver.push(ctx, job.queue, data, 0)!
	}
	if mut failed := q.shared.cfg.failed {
		failed.forget(ctx, job.id)!
	}
}
