module queue

import context
import time
import laravel.date
import laravel.db

const bulk_rows = 500

const candidates = 5

// DatabaseDriver keeps jobs in a database table, as the database
// connection does: columns id, queue, payload, attempts, reserved_at,
// available_at and created_at, which create_tables makes. A worker claims
// a job by bumping its attempts while it's still available, so two
// workers never both run it.
@[heap]
pub struct DatabaseDriver {
	connection string
	table      string
}

// new_database_driver returns a driver that keeps jobs in table on a
// database connection, '' for the default one. It always uses the
// connection's writer.
pub fn new_database_driver(connection string, table string) &DatabaseDriver {
	return &DatabaseDriver{
		connection: connection
		table:      table
	}
}

fn (d &DatabaseDriver) on(ctx context.Context) context.Context {
	cctx := if d.connection == '' { ctx } else { db.connection(ctx, d.connection) }
	return db.writer(cctx)
}

fn row(name string, payload string, available time.Time, created time.Time) db.Values {
	return {
		'queue':        db.Value(name)
		'payload':      db.Value(payload)
		'attempts':     db.Value(0)
		'available_at': db.Value(available)
		'created_at':   db.Value(created)
	}
}

pub fn (mut d DatabaseDriver) push(ctx context.Context, name string, payload string, after time.Duration) ! {
	now := date.now(ctx)
	wait := if after > 0 { after } else { 0 }
	db.table(d.table).insert(d.on(ctx), row(name, payload, now.add(wait), now))!
}

pub fn (mut d DatabaseDriver) push_bulk(ctx context.Context, name string, payloads []string) ! {
	now := date.now(ctx)
	mut start := 0
	for start < payloads.len {
		end := if start + bulk_rows < payloads.len { start + bulk_rows } else { payloads.len }
		mut rows := []db.Values{}
		for payload in payloads[start..end] {
			rows << row(name, payload, now, now)
		}
		db.table(d.table).insert_many(d.on(ctx), rows)!
		start = end
	}
}

// available matches the jobs a worker may take at now: unreserved ones
// whose time has come, and reserved ones whose lease lapsed.
fn available(q db.Query, now time.Time) db.Query {
	return q.where_group(fn [now] (q db.Query) db.Query {
		return q.where_group(fn [now] (q db.Query) db.Query {
			return q.where_null('reserved_at').where('available_at', '<=', db.Value(now))
		}).or_where('reserved_at', '<=', db.Value(now.add(-lease)))
	})
}

struct JobCandidate {
	id       i64
	attempts int
}

pub fn (mut d DatabaseDriver) reserve(ctx context.Context, queues []string) !(Reserved, bool) {
	for name in queues {
		for {
			now := date.now(ctx)
			found := available(db.table(d.table).select('id', 'attempts').where('queue', '=',
				name), now).order_by('id').limit(candidates).get[JobCandidate](db.quiet(d.on(ctx)))!
			if found.len == 0 {
				break
			}
			for candidate in found {
				job, claimed := d.claim(ctx, candidate.id, candidate.attempts, now)!
				if claimed {
					return job, true
				}
			}
		}
	}
	return no_job()
}

struct ClaimedRow {
	queue   string
	payload string
}

fn (d &DatabaseDriver) claim(ctx context.Context, id i64, attempts int, now time.Time) !(Reserved, bool) {
	claimed := available(d.attempt(id, attempts), now).update(d.on(ctx), {
		'attempts':    db.raw('attempts + 1')
		'reserved_at': db.Value(now)
	})!
	if claimed == 0 {
		return no_job()
	}
	rows := d.attempt(id, attempts + 1).select('queue', 'payload').get[ClaimedRow](d.on(ctx))!
	if rows.len == 0 {
		return no_job()
	}
	return Reserved(&DatabaseJob{
		driver:   d
		id:       id
		queue:    rows[0].queue
		payload:  rows[0].payload
		attempts: attempts + 1
	}), true
}

fn (d &DatabaseDriver) attempt(id i64, attempts int) db.Query {
	return db.table(d.table).where('id', '=', db.Value(id)).where('attempts', '=', db.Value(attempts))
}

pub fn (mut d DatabaseDriver) clear(ctx context.Context, name string) !i64 {
	return db.table(d.table).where('queue', '=', name).delete(d.on(ctx))
}

pub fn (mut d DatabaseDriver) sizes(ctx context.Context, name string) !Sizes {
	now := date.now(ctx)
	jobs := db.table(d.table).where('queue', '=', name)
	pending := available(jobs, now)
	qctx := d.on(ctx)
	pending_count := pending.count(qctx)!
	delayed := jobs.where_null('reserved_at').where('available_at', '>', db.Value(now)).count(qctx)!
	reserved := jobs.where('reserved_at', '>', db.Value(now.add(-lease))).count(qctx)!
	oldest := pending.order_by('id').limit(1).pluck[time.Time](qctx, 'created_at')!
	return Sizes{
		pending:        pending_count
		delayed:        delayed
		reserved:       reserved
		oldest_pending: if oldest.len > 0 { ?time.Time(oldest[0]) } else { none }
	}
}

// DatabaseJob is a job a worker claimed from a database table. Each of its
// writes matches the attempts it was claimed with, so a worker that lost
// its lease changes nothing.
@[heap]
struct DatabaseJob {
	driver   &DatabaseDriver
	id       i64
	queue    string
	payload  string
	attempts int
}

fn (j &DatabaseJob) queue() string {
	return j.queue
}

fn (j &DatabaseJob) payload() string {
	return j.payload
}

fn (j &DatabaseJob) attempts() int {
	return j.attempts
}

fn (mut j DatabaseJob) renew(ctx context.Context) !bool {
	renewed := j.driver.attempt(j.id, j.attempts).where_not_null('reserved_at').update(j.driver.on(ctx),
		{
		'reserved_at': db.Value(date.now(ctx))
	})!
	return renewed > 0
}

fn (mut j DatabaseJob) delete(ctx context.Context) !bool {
	deleted := j.driver.attempt(j.id, j.attempts).delete(j.driver.on(ctx))!
	return deleted > 0
}

fn (mut j DatabaseJob) release(ctx context.Context, after time.Duration) !bool {
	wait := if after > 0 { after } else { 0 }
	released := j.driver.attempt(j.id, j.attempts).update(j.driver.on(ctx), {
		'reserved_at':  db.null
		'available_at': db.Value(date.now(ctx).add(wait))
	})!
	return released > 0
}
