module queue

import context
import time
import laravel.date
import laravel.db
import laravel.jinja
import laravel.log

// Batch is a batch's progress, as the database keeps it, as Laravel's
// Bus\Batch and the Go port's queue.Batch.
pub struct Batch {
pub:
	id           string
	name         string
	total_jobs   int
	pending_jobs int
	failed_jobs  int
	created_at   time.Time
	cancelled_at ?time.Time
	finished_at  ?time.Time
}

// processed_jobs counts the jobs that ended.
pub fn (b &Batch) processed_jobs() int {
	return b.total_jobs - b.pending_jobs
}

// progress is the share of the jobs that ended, from 0 to 100.
pub fn (b &Batch) progress() int {
	if b.total_jobs == 0 {
		return 100
	}
	return b.processed_jobs() * 100 / b.total_jobs
}

pub fn (b &Batch) finished() bool {
	return b.finished_at != none
}

pub fn (b &Batch) cancelled() bool {
	return b.cancelled_at != none
}

// PendingBatch is jobs that run at once and are tracked together, as
// Laravel's Bus::batch: queue.batch makes one. Its callbacks run as its
// jobs end: then once all succeeded, catch at the first failure, finally
// once all ended. A failure cancels the batch, so its other jobs don't run,
// unless it allows failures.
pub struct PendingBatch {
	settings       ?Settings
	steps          []Step
	name           string
	thens          []Callback
	catches        []Callback
	finallies      []Callback
	allow_failures bool
}

// batch makes a batch of steps, which its dispatch sends to the queue of
// the context it gets.
pub fn batch(steps ...Step) PendingBatch {
	return PendingBatch{
		steps: steps
	}
}

// batch makes a batch of steps that goes to this queue's connection and
// queue.
pub fn (q Queue) batch(steps ...Step) PendingBatch {
	return PendingBatch{
		settings: q.Settings
		steps:    steps
	}
}

pub fn (b PendingBatch) name(name string) PendingBatch {
	return PendingBatch{
		...b
		name: name
	}
}

pub fn (b PendingBatch) then(callbacks ...Callback) PendingBatch {
	mut all := b.thens.clone()
	all << callbacks
	return PendingBatch{
		...b
		thens: all
	}
}

pub fn (b PendingBatch) catch(callbacks ...Callback) PendingBatch {
	mut all := b.catches.clone()
	all << callbacks
	return PendingBatch{
		...b
		catches: all
	}
}

pub fn (b PendingBatch) finally(callbacks ...Callback) PendingBatch {
	mut all := b.finallies.clone()
	all << callbacks
	return PendingBatch{
		...b
		finallies: all
	}
}

// allow_failures returns a copy of the batch that a failed job doesn't
// cancel.
pub fn (b PendingBatch) allow_failures() PendingBatch {
	return PendingBatch{
		...b
		allow_failures: true
	}
}

fn (b PendingBatch) settings_or() Settings {
	return b.settings or { Settings{} }
}

fn (b PendingBatch) with_settings(s Settings) PendingBatch {
	return PendingBatch{
		...b
		settings: s
	}
}

pub fn (b PendingBatch) on_connection(name string) PendingBatch {
	return b.with_settings(Settings{
		...b.settings_or()
		connection: name
	})
}

pub fn (b PendingBatch) on_queue(name string) PendingBatch {
	return b.with_settings(Settings{
		...b.settings_or()
		queue: name
	})
}

pub fn (b PendingBatch) on_group(group string) PendingBatch {
	return b.with_settings(Settings{
		...b.settings_or()
		group: group
	})
}

pub fn (b PendingBatch) delay(d time.Duration) PendingBatch {
	return b.with_settings(Settings{
		...b.settings_or()
		delay: d
		until: none
	})
}

pub fn (b PendingBatch) delay_until(t time.Time) PendingBatch {
	return b.with_settings(Settings{
		...b.settings_or()
		delay: 0
		until: t
	})
}

// step makes the batch a step of a chain: the chain goes on once the
// batch finishes, unless it was cancelled.
pub fn (b PendingBatch) step() Step {
	return Step{
		batch: &PendingBatch{
			...b
		}
	}
}

// dispatch stores the batch and queues its jobs, and returns its ID.
// Inside a database transaction its jobs are queued once the transaction
// commits.
pub fn (b PendingBatch) dispatch(ctx context.Context) !string {
	q := in_queue(ctx, b.settings, 'a queue.batch dispatch')
	spec := b.build(q)!
	q.deduplicates(spec.jobs.len)!
	wait := q.delay_at(ctx)
	db.after_commit(ctx, fn [q, spec, wait] (ctx context.Context) ! {
		q.dispatch_batch(ctx, spec, wait)!
	})!
	return spec.id
}

// BatchSpec is a batch as it is dispatched: its members, each a chain of
// one or more jobs, and its options.
struct BatchSpec {
mut:
	id         string
	name       string
	jobs       []ChainSpec
	options    BatchOptions
	connection string
	queue      string
	group      string
}

struct BatchOptions {
	then           []Encoded
	catch          []Encoded
	finally        []Encoded
	allow_failures bool
	// next is the rest of the chain that holds the batch, which goes on
	// once the batch finishes.
	next ?&ChainSpec
}

fn (b PendingBatch) build(q Queue) !&BatchSpec {
	members := q.members(b.steps)!
	for member in members {
		for l in member.jobs {
			if _ := l.batch {
				return error("queue: a chain in a batch can't hold another batch")
			}
		}
	}
	mut thens := []Encoded{}
	for cb in b.thens {
		if !cb.has_then {
			return error("queue: the batch's then callback ${cb.type_name} has no then method")
		}
		thens << cb.encode(q)!
	}
	mut catches := []Encoded{}
	for cb in b.catches {
		if !cb.has_catch {
			return error("queue: the batch's catch callback ${cb.type_name} has no catch method")
		}
		catches << cb.encode(q)!
	}
	mut finallies := []Encoded{}
	for cb in b.finallies {
		if !cb.has_finally {
			return error("queue: the batch's finally callback ${cb.type_name} has no finally method")
		}
		finallies << cb.encode(q)!
	}
	return &BatchSpec{
		id:         new_id()
		name:       b.name
		jobs:       members
		options:    BatchOptions{
			then:           thens
			catch:          catches
			finally:        finallies
			allow_failures: b.allow_failures
		}
		connection: q.connection
		queue:      q.queue
		group:      q.group
	}
}

fn (s &BatchSpec) member_ids() []string {
	mut ids := []string{}
	for member in s.jobs {
		ids << member.member_ids()
	}
	return ids
}

// NoBatches is the error of a batch in an application without a
// database to keep its progress in.
pub struct NoBatches {
	Error
}

pub fn (e NoBatches) msg() string {
	return 'queue: batches keep their progress in the database, but the application has none: set DATABASE_URL'
}

fn (q Queue) batches() !&BatchStore {
	return q.shared.cfg.batches or { return NoBatches{} }
}

fn (q Queue) dispatch_batch(ctx context.Context, spec &BatchSpec, wait time.Duration) ! {
	if q.recorded_batch(spec) {
		return
	}
	store := q.batches()!
	store.create(ctx, spec)!
	if spec.jobs.len == 0 {
		found, _ := store.find(ctx, spec.id)!
		q.call_batch(ctx, spec.options.then, 'then', found, none)
		q.call_batch(ctx, spec.options.finally, 'finally', found, none)
		q.continue_after(ctx, spec.options)!
		return
	}
	for member in spec.jobs {
		routed := ChainSpec{
			...member
			connection: first(member.connection, spec.connection)
			queue:      first(member.queue, spec.queue)
			group:      first(member.group, spec.group)
		}
		q.dispatch_chain(ctx, routed, spec.id, wait)!
	}
}

fn (q Queue) continue_after(ctx context.Context, options BatchOptions) ! {
	next := options.next or { return }
	q.dispatch_chain(ctx, *next, '', 0)!
}

// call_batch runs callbacks, and logs their errors.
fn (q Queue) call_batch(ctx context.Context, callbacks []Encoded, method string, batch ?&Batch, failure ?IError) {
	for cb in callbacks {
		q.callback(ctx, cb, method, batch, failure) or {
			id := if b := batch { b.id } else { '' }
			q.shared.logger.error(log.with_logged_error(ctx, err), err.msg(), log.attr('callback',
				cb.job), log.attr('batch', id))
		}
	}
}

fn (q Queue) callback(ctx context.Context, cb Encoded, method string, batch ?&Batch, failure ?IError) ! {
	d := q.shared.by_name[cb.job] or { return UnknownJobError{
		job: cb.job
	} }
	decoded := d.decode(ctx, cb.data, true) or {
		if err is MissingModelsError && !d.fail_when_missing_models {
			q.shared.logger.info(ctx, 'skipped a batch callback whose models are gone', log.attr('callback',
				cb.job), log.err('error', err))
			return
		}
		return err
	}
	match method {
		'then' {
			if !isnil(decoded.then) {
				b := batch or { return }
				decoded.then(ctx, b)!
			}
		}
		'catch' {
			if !isnil(decoded.catch) {
				decoded.catch(ctx, batch, failure or { error('the job failed') })!
			}
		}
		'finally' {
			if !isnil(decoded.finally) {
				b := batch or { return }
				decoded.finally(ctx, b)!
			}
		}
		else {}
	}
}

// find_batch returns a batch's progress, and false when there is none.
pub fn (q Queue) find_batch(ctx context.Context, id string) !(Batch, bool) {
	store := q.batches()!
	found, ok := store.find(ctx, id)!
	if !ok {
		return Batch{}, false
	}
	return *found, true
}

// cancel_batch cancels a batch: its jobs that haven't run yet don't.
pub fn (q Queue) cancel_batch(ctx context.Context, id string) ! {
	store := q.batches()!
	store.cancel(ctx, id)!
}

// retry_batch queues a batch's failed jobs again, and returns how many it
// queued.
pub fn (q Queue) retry_batch(ctx context.Context, id string) !int {
	store := q.batches()!
	mut failed := q.shared.cfg.failed or {
		return error("queue: failed jobs aren't kept, so the batch's failed jobs can't be retried")
	}
	found, ok := store.find(ctx, id)!
	if !ok {
		return error('queue: no batch has the ID `${id}`')
	}
	if found.cancelled() {
		return error('queue: batch `${id}` was cancelled, so its failed jobs can\'t be retried: dispatch it with `allow_failures` to retry its failed jobs')
	}
	ids := store.failed_jobs(ctx, id)!
	mut retried := 0
	for job_id in ids {
		job, has := failed.find(ctx, job_id)!
		if !has {
			continue
		}
		q.retry(ctx, job)!
		retried++
	}
	return retried
}

// Prune says which batches prune_batches deletes.
pub enum Prune {
	finished
	unfinished
	cancelled
}

// prune_batches deletes the batches that finished before a time, or the
// unfinished or cancelled ones created before it, and returns how many it
// deleted.
pub fn (q Queue) prune_batches(ctx context.Context, before time.Time, which Prune) !i64 {
	store := q.batches()!
	return store.prune(ctx, which, before)
}

// The JSON of batches, in the Go port's field order.

fn batch_value(s &BatchSpec) jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('id'), jinja.from_str(s.id))
	if s.name != '' {
		m.insert(jinja.from_str('name'), jinja.from_str(s.name))
	}
	m.insert(jinja.from_str('jobs'), jinja.from_seq(s.jobs.map(chain_value(it))))
	m.insert(jinja.from_str('options'), options_value(s.options))
	for key, value in {
		'connection': s.connection
		'queue':      s.queue
		'group':      s.group
	} {
		if value != '' {
			m.insert(jinja.from_str(key), jinja.from_str(value))
		}
	}
	return jinja.from_map(m)
}

fn batch_from(v jinja.Value) &BatchSpec {
	mut jobs := []ChainSpec{}
	list := field(v, 'jobs')
	if list.kind() == .seq {
		for item in list.try_iter() or { jinja.ValueIter{} } {
			jobs << chain_from(item)
		}
	}
	return &BatchSpec{
		id:         field_str(v, 'id')
		name:       field_str(v, 'name')
		jobs:       jobs
		options:    options_from(field(v, 'options'))
		connection: field_str(v, 'connection')
		queue:      field_str(v, 'queue')
		group:      field_str(v, 'group')
	}
}

fn options_value(o BatchOptions) jinja.Value {
	mut m := jinja.new_value_map()
	if o.then.len > 0 {
		m.insert(jinja.from_str('then'), encoded_list(o.then))
	}
	if o.catch.len > 0 {
		m.insert(jinja.from_str('catch'), encoded_list(o.catch))
	}
	if o.finally.len > 0 {
		m.insert(jinja.from_str('finally'), encoded_list(o.finally))
	}
	if o.allow_failures {
		m.insert(jinja.from_str('allow_failures'), jinja.from_bool(true))
	}
	if next := o.next {
		m.insert(jinja.from_str('next'), chain_value(*next))
	}
	return jinja.from_map(m)
}

fn options_from(v jinja.Value) BatchOptions {
	next := field(v, 'next')
	return BatchOptions{
		then:           encoded_list_from(field(v, 'then'))
		catch:          encoded_list_from(field(v, 'catch'))
		finally:        encoded_list_from(field(v, 'finally'))
		allow_failures: field(v, 'allow_failures').is_true()
		next:           if next.kind() == .map { &ChainSpec{
				...chain_from(next)
			} } else { none }
	}
}

fn now_of(ctx context.Context) time.Time {
	return date.now(ctx)
}
