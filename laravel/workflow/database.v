module workflow

import context
import time
import laravel.date
import laravel.db
import laravel.schema

// prune_chunk is how many runs one prune statement deletes, within every
// database's limit on placeholders.
const prune_chunk = 200

// number_tries is how many times a resume, a unique start, or a token
// claim tries again while others take the number, the key, or the token
// it read.
const number_tries = 10

const runs_table = 'workflow_runs'
const steps_table = 'workflow_steps'
const waits_table = 'workflow_waits'
const resumes_table = 'workflow_resumes'
const attributes_table = 'workflow_attributes'

const unfinished = ['pending', 'waiting', 'running']

// DatabaseStore implements Store using five database tables:
// workflow_runs, workflow_steps, workflow_waits, workflow_resumes and
// workflow_attributes. Each statement commits on its own, on the writer,
// so concurrent waits and resumes observe each other's writes.
//
// workflow_runs.lease_token holds the active Lease token while a worker
// holds a run, so stalled advances whose lease expired cannot write to
// the run, its steps, its waits, or its attributes.
//
// A row of workflow_waits means the run owns the token, and the primary
// key on the token keeps two runs from owning it. Its number is the value
// the run waits for now, or NULL when it doesn't wait. workflow_resumes
// numbers the values each run keeps for each token, and its primary key
// on the run, token and number keeps two resumes from taking one number.
// A run gives up its tokens in the statement after the one that finishes
// it. If the process stops in between, the next run that claims one of
// those tokens finds its owner finished and takes the token over.
pub struct DatabaseStore {
	// connection names the database connection, or '' for the default.
	connection string
	prefix     string
}

// new_database_store returns a DatabaseStore on the database connection
// named connection, or the default one when it's ''. The Go port takes
// the connection itself; here the context carries the database.
pub fn new_database_store(connection string) &DatabaseStore {
	return &DatabaseStore{
		connection: connection
	}
}

// with_prefix returns a copy of s whose table names are prefixed with
// prefix, such as app_ for app_workflow_runs.
pub fn (s &DatabaseStore) with_prefix(prefix string) &DatabaseStore {
	return &DatabaseStore{
		connection: s.connection
		prefix:     prefix
	}
}

fn (s &DatabaseStore) table(name string) db.Query {
	q := db.table(s.prefix + name)
	return if s.connection != '' { q.connection(s.connection) } else { q }
}

// on returns ctx outside any transaction it carries, as the Go port's
// store runs on the connection itself, and reading from the writer, so
// each statement sees the writes before it.
fn on(ctx context.Context) context.Context {
	return db.writer(db.outside(ctx))
}

fn (s &DatabaseStore) run_query(id RunID) db.Query {
	return s.table(runs_table).where('id', '=', id)
}

fn (s &DatabaseStore) holding(id RunID, lease Lease) db.Query {
	return s.run_query(id).where('status', '=', 'running').where('lease_token', '=', lease)
}

fn (s &DatabaseStore) check_lease(ctx context.Context, id RunID, lease Lease) ! {
	if !s.holding(id, lease).exists(on(ctx))! {
		return lease_lost()
	}
}

// kept is the values that run keeps for token.
fn (s &DatabaseStore) kept(run RunID, token string) db.Query {
	return s.table(resumes_table).where('run_id', '=', run).where('token', '=', token)
}

fn (s &DatabaseStore) wait_row(token string, run RunID) db.Query {
	return s.table(waits_table).where('token', '=', token).where('run_id', '=', run)
}

struct RunRow {
	id          string
	workflow    string
	input       string
	context     string
	connection  string
	queue       string
	status      string
	output      ?string
	error       ?string
	wake_at     ?time.Time
	created_at  time.Time
	finished_at ?time.Time
	purge_data  bool
}

const run_columns = ['id', 'workflow', 'input', 'context', 'connection', 'queue', 'status',
	'output', 'error', 'wake_at', 'created_at', 'finished_at', 'purge_data']

struct EntryRow {
	kind        string
	name        string
	status      string
	tries       int
	output      ?string
	error       ?string
	wake_at     ?time.Time
	started_at  time.Time
	finished_at ?time.Time
}

struct AttributeRow {
	run_id string
	name   string
	value  string
}

// time_or_null returns t, or NULL for the zero time.
fn time_or_null(t time.Time) db.Value {
	return if is_zero(t) { db.null } else { db.Value(t) }
}

// nullable returns s, or NULL when it's empty.
fn nullable(s string) db.Value {
	return if s == '' { db.null } else { db.Value(s) }
}

fn (row RunRow) record() !RunRecord {
	status := parse_status(row.status) or {
		return error('workflow: the run ${row.id} has an invalid status: ${err.msg()}')
	}
	return RunRecord{
		id:          RunID(row.id)
		workflow:    row.workflow
		input:       row.input
		context:     row.context
		connection:  row.connection
		queue:       row.queue
		status:      status
		output:      row.output or { '' }
		error:       row.error or { '' }
		wake_at:     row.wake_at or { time.Time{} }
		created_at:  row.created_at
		finished_at: row.finished_at or { time.Time{} }
		attributes:  map[string]string{}
		purge:       row.purge_data
	}
}

fn (s &DatabaseStore) select_runs(ctx context.Context, q db.Query) ![]RunRecord {
	rows := q.select(...run_columns).get[RunRow](on(ctx))!
	mut runs := []RunRecord{cap: rows.len}
	mut by_id := map[string]int{}
	mut ids := []string{cap: rows.len}
	for i, row in rows {
		runs << row.record()!
		by_id[row.id] = i
		ids << row.id
	}
	for start := 0; start < ids.len; start += prune_chunk {
		end := if start + prune_chunk < ids.len { start + prune_chunk } else { ids.len }
		attributes := s.table(attributes_table).where_in('run_id', ids[start..end]).select('run_id',
			'name', 'value').get[AttributeRow](on(ctx))!
		for a in attributes {
			i := by_id[a.run_id] or { continue }
			runs[i].attributes[a.name] = a.value
		}
	}
	return runs
}

fn (s &DatabaseStore) write_attributes(ctx context.Context, id RunID, attributes map[string]string) ! {
	if attributes.len == 0 {
		return
	}
	mut names := attributes.keys()
	names.sort()
	mut rows := []db.Values{cap: names.len}
	for name in names {
		rows << db.Values({
			'run_id': db.Value(id)
			'name':   db.Value(name)
			'value':  db.Value(attributes[name])
		})
	}
	s.table(attributes_table).insert_many(on(ctx), rows)!
}

// release_tokens gives up the runs' tokens.
fn (s &DatabaseStore) release_tokens(ctx context.Context, ids []string) ! {
	s.table(waits_table).where_in('run_id', ids).delete(on(ctx))!
}

// forget_values deletes the values the runs keep.
fn (s &DatabaseStore) forget_values(ctx context.Context, ids []string) ! {
	s.table(resumes_table).where_in('run_id', ids).delete(on(ctx))!
}

// owner returns the unfinished run that owns token, taking the token from
// an owner that finished without giving it up.
fn (s &DatabaseStore) owner(ctx context.Context, token string) !Waiter {
	owners := s.table(waits_table).where('token', '=', token).pluck[string](on(ctx), 'run_id')!
	if owners.len == 0 {
		return Waiter{}
	}
	owner := RunID(owners[0])
	active := s.run_query(owner).where_in('status', unfinished).exists(on(ctx))!
	if active {
		return Waiter{
			id:    owner
			found: true
		}
	}
	s.wait_row(token, owner).delete(on(ctx))!
	return Waiter{}
}

// take makes run own token, waiting for number, unless another unfinished
// run owns it.
fn (s &DatabaseStore) take(ctx context.Context, token string, run RunID, number int) ! {
	n := if number <= 0 { db.null } else { db.Value(number) }
	for _ in 0 .. number_tries {
		inserted := s.table(waits_table).insert_or_ignore(on(ctx), [
			db.Values({
				'token':      db.Value(token)
				'run_id':     db.Value(run)
				'number':     n
				'resumed_at': db.null
			}),
		])!
		if inserted == 1 {
			return
		}
		owner := s.owner(ctx, token)!
		if owner.found && owner.id == run {
			s.wait_row(token, run).update(on(ctx), {
				'number':     n
				'resumed_at': db.null
			})!
			return
		}
		if owner.found {
			return TokenOwnedError{
				token: token
				owner: owner.id
			}
		}
		// The owner finished, so try to take the token again.
	}
	return error('workflow: the token `${token}` changed hands too often to claim')
}

// finish saves a finished run's fields, as record holds them, to the run
// that guarded selects, and gives up the run's unique key and lease. It
// reports false when guarded selects no run.
fn (s &DatabaseStore) finish(ctx context.Context, record RunRecord, guarded db.Query) !bool {
	mut values := db.Values({
		'status':       db.Value(record.status.str())
		'output':       nullable(record.output)
		'error':        nullable(record.error)
		'wake_at':      db.null
		'finished_at':  time_or_null(record.finished_at)
		'leased_until': db.null
		'lease_token':  db.null
		'unique_key':   db.null
	})
	if record.purge {
		values['input'] = record.input
		values['context'] = record.context
	}
	if guarded.update(on(ctx), values)! == 0 {
		return false
	}
	id := record.id
	if record.purge {
		s.table(steps_table).where('run_id', '=', id).update(on(ctx), {
			'output': db.null
			'error':  db.null
		})!
	}
	s.release_tokens(ctx, [id])!
	if record.status != .failed || record.purge {
		s.forget_values(ctx, [id])!
	}
	return true
}

pub fn (mut s DatabaseStore) create(ctx context.Context, run NewRun) !RunID {
	record := new_record(run)
	row := db.Values({
		'id':         db.Value(record.id)
		'workflow':   db.Value(record.workflow)
		'input':      db.Value(record.input)
		'context':    db.Value(record.context)
		'connection': db.Value(record.connection)
		'queue':      db.Value(record.queue)
		'status':     db.Value(record.status.str())
		'wake_at':    time_or_null(record.wake_at)
		'created_at': db.Value(record.created_at)
		'unique_key': nullable(run.unique)
		'purge_data': db.Value(record.purge)
	})
	if run.unique == '' {
		s.table(runs_table).insert(on(ctx), row)!
		s.created(ctx, run)!
		return RunID('')
	}
	for _ in 0 .. number_tries {
		if s.table(runs_table).insert_or_ignore(on(ctx), [row])! == 1 {
			s.created(ctx, run)!
			return RunID('')
		}
		// The run holding the key may finish before it's read, so try
		// again then.
		holders := s.table(runs_table).where('unique_key', '=', run.unique).pluck[string](on(ctx),
			'id')!
		if holders.len > 0 {
			return RunID(holders[0])
		}
	}
	return error("workflow: the run with the unique key `${run.unique}` couldn't be saved")
}

// created claims the tokens of a run create saved and writes its
// attributes. When another unfinished run owns one of the tokens, it
// deletes the run again.
fn (s &DatabaseStore) created(ctx context.Context, run NewRun) ! {
	for token in run.tokens {
		s.take(ctx, token, run.id, 0) or {
			s.release_tokens(ctx, [run.id])!
			s.run_query(run.id).delete(on(ctx))!
			return err
		}
	}
	s.write_attributes(ctx, run.id, run.attributes)!
}

pub fn (mut s DatabaseStore) claim(ctx context.Context, id RunID, lease time.Duration) !Claim {
	now := time.now()
	token := new_lease()
	claimed := s.run_query(id).where_in('status', unfinished).where_group(fn [now] (q db.Query) db.Query {
		return q.where_null('leased_until').or_where('leased_until', '<=', now)
	}).update(on(ctx), {
		'status':       db.Value('running')
		'leased_until': db.Value(now.add(lease))
		'lease_token':  db.Value(token)
	})!
	if claimed == 0 {
		statuses := s.run_query(id).pluck[string](on(ctx), 'status')!
		if statuses.len == 0 {
			return Claim{
				state: .ended
			}
		}
		status := parse_status(statuses[0]) or { Status.failed }
		return Claim{
			state: if status.ended() { ClaimState.ended } else { ClaimState.held }
		}
	}
	found := s.find(ctx, id)!
	if !found.found {
		return Claim{
			state: .ended
		}
	}
	entries := s.entries(ctx, id)!
	return Claim{
		state:   .claimed
		run:     found.run
		entries: entries
		lease:   token
	}
}

pub fn (mut s DatabaseStore) record(ctx context.Context, id RunID, lease Lease, entry Entry) ! {
	s.check_lease(ctx, id, lease)!
	s.table(steps_table).upsert(on(ctx), [
		db.Values({
			'run_id':      db.Value(id)
			'kind':        db.Value(entry.kind.str())
			'name':        db.Value(entry.name)
			'status':      db.Value(entry.status.str())
			'tries':       db.Value(entry.tries)
			'output':      nullable(entry.output)
			'error':       nullable(entry.error)
			'wake_at':     time_or_null(entry.wake_at)
			'started_at':  db.Value(entry.started_at)
			'finished_at': time_or_null(entry.finished_at)
		}),
	], ['run_id', 'kind', 'name'], ['status', 'tries', 'output', 'error', 'wake_at', 'finished_at'])!
}

pub fn (mut s DatabaseStore) wait(ctx context.Context, id RunID, lease Lease, token string, number int) !Received {
	s.check_lease(ctx, id, lease)!
	s.take(ctx, token, id, number)!
	values := s.kept(id, token).where('number', '=', number).pluck[string](on(ctx), 'value')!
	if values.len == 0 {
		return Received{}
	}
	s.stop_waiting(ctx, id, lease, token)!
	return Received{
		value: values[0]
		ok:    true
	}
}

pub fn (mut s DatabaseStore) stop_waiting(ctx context.Context, id RunID, lease Lease, token string) ! {
	s.check_lease(ctx, id, lease)!
	s.wait_row(token, id).update(on(ctx), {
		'number':     db.null
		'resumed_at': db.null
	})!
}

pub fn (mut s DatabaseStore) resume(ctx context.Context, token string, value string) !Resumed {
	owner := s.owner(ctx, token)!
	if !owner.found {
		return Resumed{}
	}
	number := s.keep(ctx, owner.id, token, value)!
	s.wait_row(token, owner.id).where_not_null('number').where('number', '<=', number).update(on(ctx),
		{
		'resumed_at': db.Value(date.now(ctx))
	})!
	due := s.wait_row(token, owner.id).where_not_null('number').where('number', '<=', number).exists(on(ctx))!
	return Resumed{
		owner: owner.id
		due:   due
	}
}

// keep adds value to the end of the values that owner keeps for token,
// and returns its number.
fn (s &DatabaseStore) keep(ctx context.Context, owner RunID, token string, value string) !i64 {
	for _ in 0 .. number_tries {
		last := s.kept(owner, token).max[db.Value](on(ctx), 'number')!
		mut next := i64(1)
		match last {
			i64 { next = last + 1 }
			int { next = i64(last) + 1 }
			u64 { next = i64(last) + 1 }
			f64 { next = i64(last) + 1 }
			string { next = last.i64() + 1 }
			else {}
		}
		inserted := s.table(resumes_table).insert_or_ignore(on(ctx), [
			db.Values({
				'run_id':     db.Value(owner)
				'token':      db.Value(token)
				'number':     db.Value(next)
				'value':      db.Value(value)
				'created_at': db.Value(date.now(ctx))
			}),
		])!
		if inserted == 1 {
			return next
		}
	}
	return error('workflow: the token `${token}` got too many resumes at once to number its value')
}

pub fn (mut s DatabaseStore) waiting(ctx context.Context, token string) !Waiter {
	runs := s.table(waits_table).where('token', '=', token).where_not_null('number').pluck[string](on(ctx),
		'run_id')!
	if runs.len == 0 {
		return Waiter{}
	}
	return Waiter{
		id:    RunID(runs[0])
		found: true
	}
}

pub fn (mut s DatabaseStore) set_attributes(ctx context.Context, id RunID, lease Lease, attributes map[string]string) ! {
	s.check_lease(ctx, id, lease)!
	s.table(attributes_table).where('run_id', '=', id).delete(on(ctx))!
	s.write_attributes(ctx, id, attributes)!
}

pub fn (mut s DatabaseStore) renew(ctx context.Context, id RunID, lease Lease, duration time.Duration) ! {
	renewed := s.holding(id, lease).update(on(ctx), {
		'leased_until': db.Value(time.now().add(duration))
	})!
	if renewed == 0 {
		return lease_lost()
	}
}

pub fn (mut s DatabaseStore) release(ctx context.Context, id RunID, lease Lease, outcome Outcome, now time.Time) ! {
	if outcome.status != .completed && outcome.status != .failed {
		released := s.holding(id, lease).update(on(ctx), {
			'status':       db.Value('waiting')
			'wake_at':      time_or_null(outcome.wake_at)
			'leased_until': db.null
			'lease_token':  db.null
		})!
		if released == 0 {
			return lease_lost()
		}
		return
	}
	found := s.find(ctx, id)!
	if !found.found {
		return lease_lost()
	}
	mut record := found.run
	record.end(outcome, now)
	if !s.finish(ctx, record, s.holding(id, lease))! {
		return lease_lost()
	}
}

pub fn (mut s DatabaseStore) find(ctx context.Context, id RunID) !Found {
	runs := s.select_runs(ctx, s.run_query(id))!
	if runs.len == 0 {
		return Found{}
	}
	return Found{
		run:   runs[0]
		found: true
	}
}

pub fn (mut s DatabaseStore) entries(ctx context.Context, id RunID) ![]Entry {
	rows := s.table(steps_table).where('run_id', '=', id).select('kind', 'name', 'status',
		'tries', 'output', 'error', 'wake_at', 'started_at', 'finished_at').order_by('id').get[EntryRow](on(ctx))!
	mut entries := []Entry{cap: rows.len}
	for row in rows {
		entries << Entry{
			kind:        parse_kind(row.kind)
			name:        row.name
			status:      parse_status(row.status) or { Status.pending }
			tries:       row.tries
			output:      row.output or { '' }
			error:       row.error or { '' }
			wake_at:     row.wake_at or { time.Time{} }
			started_at:  row.started_at
			finished_at: row.finished_at or { time.Time{} }
		}
	}
	return entries
}

fn parse_kind(name string) Kind {
	return match name {
		'sleep' { Kind.sleep }
		'wait' { Kind.wait }
		'inbox' { Kind.inbox }
		else { Kind.step }
	}
}

pub fn (mut s DatabaseStore) list(ctx context.Context, filter Filter) ![]RunRecord {
	mut q := s.table(runs_table)
	if status := filter.status {
		q = q.where('status', '=', status.str())
	}
	if filter.workflow != '' {
		q = q.where('workflow', '=', filter.workflow)
	}
	mut names := filter.attributes.keys()
	names.sort()
	for name in names {
		labelled := db.table(s.prefix + attributes_table).where('name', '=', name).where('value',
			'=', filter.attributes[name]).select('run_id')
		q = q.where_in_sub('id', labelled)
	}
	q = q.order_by_desc('id')
	if filter.limit > 0 {
		q = q.limit(filter.limit)
	}
	return s.select_runs(ctx, q)
}

pub fn (mut s DatabaseStore) cancel(ctx context.Context, id RunID, reason string, now time.Time) !bool {
	found := s.find(ctx, id)!
	if !found.found || found.run.status.ended() {
		return false
	}
	mut record := found.run
	record.cancel(reason, now)
	return s.finish(ctx, record, s.run_query(id).where_in('status', unfinished))
}

pub fn (mut s DatabaseStore) retry(ctx context.Context, id RunID, now time.Time) !bool {
	retried := s.run_query(id).where('status', '=', 'failed').where('purge_data', '=', false).update(on(ctx),
		{
		'status':      db.Value('pending')
		'error':       db.null
		'wake_at':     db.Value(now)
		'finished_at': db.null
	})!
	if retried == 0 {
		return false
	}
	s.table(steps_table).where('run_id', '=', id).where('status', '=', 'failed').delete(on(ctx))!
	return true
}

pub fn (mut s DatabaseStore) overdue(ctx context.Context, now time.Time) ![]RunRecord {
	resumed := db.table(s.prefix + waits_table).where_not_null('number').where_not_null('resumed_at').select('run_id')
	system := time.now()
	q := s.table(runs_table).where_group(fn [now, system, resumed] (q db.Query) db.Query {
		return q.where_group(fn [now] (q db.Query) db.Query {
			return q.where_in('status', ['pending', 'waiting']).where('wake_at', '<=', now)
		}).or_where_group(fn [system] (q db.Query) db.Query {
			return q.where('status', '=', 'running').where_group(fn [system] (q db.Query) db.Query {
				return q.where_null('leased_until').or_where('leased_until', '<=', system)
			})
		}).or_where_group(fn [resumed] (q db.Query) db.Query {
			return q.where('status', '=', 'waiting').where_in_sub('id', resumed)
		})
	})
	return s.select_runs(ctx, q.order_by('id'))
}

pub fn (mut s DatabaseStore) prune(ctx context.Context, before time.Time) !i64 {
	mut deleted := i64(0)
	for {
		ids := s.table(runs_table).where('finished_at', '<', before).order_by('finished_at').limit(prune_chunk).pluck[string](on(ctx),
			'id')!
		if ids.len == 0 {
			return deleted
		}
		s.table(steps_table).where_in('run_id', ids).delete(on(ctx))!
		s.table(attributes_table).where_in('run_id', ids).delete(on(ctx))!
		s.release_tokens(ctx, ids)!
		s.forget_values(ctx, ids)!
		deleted += s.table(runs_table).where_in('id', ids).delete(on(ctx))!
	}
	return deleted
}

// create_tables creates the five tables of the database workflow store:
// workflow_runs, workflow_steps, workflow_waits, workflow_resumes and
// workflow_attributes. Register it as a migration:
//
//	db.Migration{name: '2026_01_01_000000_create_workflow_tables', run: workflow.create_tables}
pub fn create_tables(ctx context.Context) ! {
	schema.create(ctx, runs_table, fn (mut table schema.Blueprint) {
		table.string('id').length(36).primary()
		table.string('workflow')
		table.long_text('input')
		table.long_text('context')
		table.string('connection')
		table.string('queue')
		table.string('status').length(16)
		table.long_text('output').nullable()
		table.text('error').nullable()
		table.timestamp('wake_at').nullable()
		table.timestamp('leased_until').nullable()
		table.string('lease_token').length(36).nullable()
		table.timestamp('created_at')
		table.timestamp('finished_at').nullable()
		table.string('unique_key').nullable().unique()
		table.boolean('purge_data').default(false)
		table.index('workflow', 'id')
		table.index('status', 'wake_at')
		table.index('finished_at')
	})!
	schema.create(ctx, steps_table, fn (mut table schema.Blueprint) {
		table.id()
		table.string('run_id').length(36)
		table.string('kind').length(8)
		table.string('name')
		table.string('status').length(16)
		table.integer('tries')
		table.long_text('output').nullable()
		table.text('error').nullable()
		table.timestamp('wake_at').nullable()
		table.timestamp('started_at')
		table.timestamp('finished_at').nullable()
		table.unique('run_id', 'kind', 'name')
	})!
	schema.create(ctx, waits_table, fn (mut table schema.Blueprint) {
		table.string('token').primary()
		table.string('run_id').length(36)
		table.integer('number').nullable()
		table.timestamp('resumed_at').nullable()
		table.index('run_id')
	})!
	schema.create(ctx, resumes_table, fn (mut table schema.Blueprint) {
		table.string('run_id').length(36)
		table.string('token')
		table.big_integer('number')
		table.long_text('value')
		table.timestamp('created_at')
		table.primary('run_id', 'token', 'number')
	})!
	schema.create(ctx, attributes_table, fn (mut table schema.Blueprint) {
		table.string('run_id').length(36)
		table.string('name')
		table.string('value')
		table.primary('run_id', 'name')
		table.index('name', 'value')
	})!
}
