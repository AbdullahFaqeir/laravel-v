module queue

import context
import time
import laravel.db
import laravel.jinja

// batch_chunk is how many members one statement inserts or updates.
const batch_chunk = 200

// BatchStore keeps batches' progress in two tables: one row for each
// batch, and one for each of its members with its status, as the Go
// port's BatchStore.
@[heap]
pub struct BatchStore {
	connection string
	table      string
	jobs_table string
}

// new_batch_store keeps batches on a database connection ('' for the
// default one), in table and jobs_table.
pub fn new_batch_store(connection string, table string, jobs_table string) &BatchStore {
	return &BatchStore{
		connection: connection
		table:      table
		jobs_table: jobs_table
	}
}

fn (s &BatchStore) on(ctx context.Context) context.Context {
	cctx := if s.connection == '' { ctx } else { db.connection(ctx, s.connection) }
	return db.writer(cctx)
}

const member_pending = 'pending'
const member_succeeded = 'succeeded'
const member_failed = 'failed'
const member_skipped = 'skipped'

// Reached is which of a batch's callbacks a change of status made due.
struct Reached {
	then      bool
	catch     bool
	finally   bool
	cancelled bool
	options   BatchOptions
}

fn (s &BatchStore) create(ctx context.Context, spec &BatchSpec) ! {
	options := jinja.marshal(options_value(spec.options), jinja.MarshalOptions{}) or {
		return error("queue: the batch couldn't be encoded: ${err.msg()}")
	}
	members := spec.member_ids()
	now := now_of(ctx)
	mut record_row := db.row({
		'id':           db.Value(spec.id)
		'name':         spec.name
		'total_jobs':   members.len
		'pending_jobs': members.len
		'failed_jobs':  0
		'options':      options
		'created_at':   now
		'finished_at':  db.null
	})
	if members.len == 0 {
		record_row['finished_at'] = now
	}
	db.transaction(s.on(ctx), fn [s, spec, record_row, members] (ctx context.Context) ! {
		db.table(s.table).insert(ctx, record_row)!
		s.insert_members(ctx, spec.id, members)!
	})!
}

fn (s &BatchStore) insert_members(ctx context.Context, batch string, members []string) ! {
	for start := 0; start < members.len; start += batch_chunk {
		end := if start + batch_chunk < members.len { start + batch_chunk } else { members.len }
		mut rows := []db.Values{}
		for member in members[start..end] {
			rows << db.row({
				'batch_id': db.Value(batch)
				'job_id':   member
				'status':   member_pending
			})
		}
		db.table(s.jobs_table).insert_many(ctx, rows)!
	}
}

@[heap]
struct Due {
mut:
	reached ?Reached
}

// record moves a member from pending to a status, and the rest of its
// chain with it: a failed or skipped member skips the jobs after it, and a
// retried one that now succeeds brings them back. joined are members a
// succeeded job added. It returns the callbacks that are due, and false
// when the change made none due.
fn (s &BatchStore) record(ctx context.Context, id string, member string, to string, rest []string, joined []string) !(Reached, bool) {
	mut due := &Due{}
	db.transaction(s.on(ctx), fn [s, id, member, to, rest, joined, mut due] (ctx context.Context) ! {
		mut changed := s.set_status(ctx, id, [member], member_pending, to)!
		mut retried := false
		if to == member_succeeded && changed == 0 {
			changed = s.set_status(ctx, id, [member], member_failed, to)!
			retried = changed > 0
		}
		mut skipped, mut revived := i64(0), i64(0)
		if to == member_failed || to == member_skipped {
			skipped = s.set_status(ctx, id, rest, member_pending, member_skipped)!
		} else if retried {
			revived = s.set_status(ctx, id, rest, member_skipped, member_pending)!
		}
		if changed == 0 && skipped == 0 {
			return
		}
		added := if to == member_succeeded { joined } else { []string{} }
		s.insert_members(ctx, id, added)!
		failed_by := if to == member_failed {
			changed
		} else if retried {
			i64(-1)
		} else {
			i64(0)
		}
		mut pending_by := skipped - revived - i64(added.len)
		if to != member_failed {
			pending_by += changed
		}
		db.table(s.table).where('id', '=', id).update(ctx, {
			'total_jobs':   db.raw('total_jobs + ?', added.len)
			'pending_jobs': db.raw('pending_jobs - ?', pending_by)
			'failed_jobs':  db.raw('failed_jobs + ?', failed_by)
		})!
		reached, ok := s.reach(ctx, id, to == member_failed && changed > 0, pending_by, failed_by)!
		if ok {
			due.reached = reached
		}
	})!
	reached := due.reached or { return Reached{}, false }
	return reached, true
}

struct BatchState {
	pending_jobs i64
	failed_jobs  i64
	cancelled_at ?time.Time
	finished_at  ?time.Time
	options      string
}

// reach settles a batch's cancelled and finished times after a change,
// and says which callbacks the change made due.
fn (s &BatchStore) reach(ctx context.Context, id string, failed bool, pending_by i64, failed_by i64) !(Reached, bool) {
	selected := db.table(s.table).where('id', '=', id)
	rows := selected.select('pending_jobs', 'failed_jobs', 'cancelled_at', 'finished_at', 'options').get[BatchState](ctx)!
	if rows.len == 0 {
		return Reached{}, false
	}
	state := rows[0]
	options := options_from(jinja.from_json(state.options) or {
		return error("queue: the options of the selected ${id} couldn't be read: ${err.msg()}")
	})
	mut cancelled := state.cancelled_at != none
	finished := state.finished_at != none
	now := now_of(ctx)
	if failed && !options.allow_failures && !cancelled {
		selected.update(ctx, {
			'cancelled_at': now
		})!
		cancelled = true
	}
	finished_now := state.pending_jobs - state.failed_jobs == 0
	if finished_now != finished {
		selected.update(ctx, {
			'finished_at': if finished_now { db.Value(now) } else { db.null }
		})!
	}
	return Reached{
		then:      !cancelled && state.pending_jobs + pending_by > 0 && state.pending_jobs == 0
		catch:     failed && state.failed_jobs - failed_by == 0
		finally:   finished_now && !finished
		cancelled: cancelled
		options:   options
	}, true
}

fn (s &BatchStore) set_status(ctx context.Context, id string, members []string, from string, to string) !i64 {
	mut moved := i64(0)
	for start := 0; start < members.len; start += batch_chunk {
		end := if start + batch_chunk < members.len { start + batch_chunk } else { members.len }
		moved += db.table(s.jobs_table).where('batch_id', '=', id).where('status', '=', from).where_in('job_id',
			members[start..end]).update(ctx, {
			'status': to
		})!
	}
	return moved
}

fn (s &BatchStore) cancel(ctx context.Context, id string) ! {
	db.table(s.table).where('id', '=', id).where_null('cancelled_at').update(s.on(ctx), {
		'cancelled_at': now_of(ctx)
	})!
}

fn (s &BatchStore) cancelled(ctx context.Context, id string) !bool {
	return db.table(s.table).where('id', '=', id).where_not_null('cancelled_at').exists(s.on(ctx))
}

fn (s &BatchStore) failed_jobs(ctx context.Context, id string) ![]string {
	return db.table(s.jobs_table).where('batch_id', '=', id).where('status', '=', member_failed).order_by('job_id').pluck[string](s.on(ctx),
		'job_id')
}

fn (s &BatchStore) prune(ctx context.Context, which Prune, before time.Time) !i64 {
	mut deleted := i64(0)
	for {
		mut selected := db.table(s.table)
		selected = match which {
			.unfinished { selected.where_null('finished_at').where('created_at', '<', before) }
			.cancelled { selected.where_not_null('cancelled_at').where('created_at', '<', before) }
			.finished { selected.where_not_null('finished_at').where('finished_at', '<', before) }
		}
		ids := selected.order_by('id').limit(batch_chunk).pluck[string](s.on(ctx), 'id')!
		if ids.len == 0 {
			return deleted
		}
		mut n := &BatchCount{}
		db.transaction(s.on(ctx), fn [s, ids, mut n] (ctx context.Context) ! {
			db.table(s.jobs_table).where_in('batch_id', ids).delete(ctx)!
			n.n = db.table(s.table).where_in('id', ids).delete(ctx)!
		})!
		deleted += n.n
	}
	return deleted
}

@[heap]
struct BatchCount {
mut:
	n i64
}

struct BatchRow {
	name         ?string
	total_jobs   int
	pending_jobs int
	failed_jobs  int
	created_at   time.Time
	cancelled_at ?time.Time
	finished_at  ?time.Time
}

// find returns a batch's progress, and false when there is none.
fn (s &BatchStore) find(ctx context.Context, id string) !(&Batch, bool) {
	rows := db.table(s.table).select('name', 'total_jobs', 'pending_jobs', 'failed_jobs', 'created_at',
		'cancelled_at', 'finished_at').where('id', '=', id).get[BatchRow](s.on(ctx))!
	if rows.len == 0 {
		return &Batch{}, false
	}
	found_row := rows[0]
	return &Batch{
		id:           id
		name:         found_row.name or { '' }
		total_jobs:   found_row.total_jobs
		pending_jobs: found_row.pending_jobs
		failed_jobs:  found_row.failed_jobs
		created_at:   found_row.created_at
		cancelled_at: found_row.cancelled_at
		finished_at:  found_row.finished_at
	}, true
}
