module queue

import context
import sync
import time
import laravel.cache
import laravel.date
import laravel.db
import laravel.log

// Config is what new builds an application's queue from.
pub struct Config {
pub:
	// default names the connection jobs go to when a dispatch names none.
	default string
	// connections are the queue connections by name.
	connections map[string]Connection
	// testing sends every job to the default connection, as an
	// application in its testing environment does.
	testing bool
	// jobs are the job types the application dispatches and its workers
	// run.
	jobs []Definition
	// cache counts the errors of jobs with max_errors, and keeps debounced
	// dispatches; a memory cache when it's nil.
	cache &cache.Cache = unsafe { nil }
	// failed keeps the jobs that fail for good; none keeps them nowhere.
	failed ?&FailedJobs
	// batches keeps batches' progress; without it, a batch can't be
	// dispatched.
	batches ?&BatchStore
	logger &log.Logger = unsafe { nil }
	// processed and failed_job hear each job a worker settles, such as to
	// dispatch them as events.
	processed  fn (ctx context.Context, e JobProcessed) = unsafe { nil }
	failed_job fn (ctx context.Context, e JobFailed)    = unsafe { nil }
	// skipped hears each Unique job that wasn't queued because another
	// held its lock.
	skipped fn (ctx context.Context, e UniqueJobSkipped) = unsafe { nil }
	// cache_store opens the cache store a Unique job's unique_via names.
	cache_store fn (name string) !&cache.Cache = unsafe { nil }
	// unit readies the context of each job's run, such as with the
	// memos of one unit of work.
	unit fn (ctx context.Context) context.Context = unsafe { nil }
}

// Connection is a queue connection: its driver, and the queue its jobs go
// to when a dispatch names none.
pub struct Connection {
pub mut:
	driver Driver
	queue  string
}

// Shared is what every Queue of an application shares.
@[heap]
struct Shared {
	cfg     Config
	by_name map[string]Definition
	by_type map[string]Definition
	cache   &cache.Cache = unsafe { nil }
	logger  &log.Logger  = unsafe { nil }
	testing bool
mut:
	connections map[string]Connection
	mu          &sync.Mutex = sync.new_mutex()
	fake        ?Recorder
}

// Settings are where and when a Queue sends its jobs.
struct Settings {
	connection       string
	queue            string
	delay            time.Duration
	until            ?time.Time
	group            string
	deduplication_id string
}

// Queue dispatches jobs. Its methods return a new Queue, so one can be
// kept and reused; queue.from returns the application's.
pub struct Queue {
	Settings
	shared &Shared = unsafe { nil }
}

// new builds an application's queue, and returns the problems it finds: a
// job listed twice under one name, or a default connection that isn't one.
pub fn new(cfg Config) (Queue, []string) {
	mut problems := []string{}
	mut by_name := map[string]Definition{}
	mut by_type := map[string]Definition{}
	for d in cfg.jobs {
		if d.problem != '' {
			problems << 'queue: ${d.problem}'
			continue
		}
		if d.model_problems.len > 0 {
			problems << d.model_problems.map('queue: ${it}')
			continue
		}
		if existing := by_name[d.name] {
			if existing.type_name != d.type_name {
				problems << 'queue: ${existing.type_name} and ${d.type_name} are both named ${d.name}: give one a job_name method'
				continue
			}
		}
		by_name[d.name] = d
		by_type[d.type_name] = d
	}
	if cfg.default !in cfg.connections {
		mut names := cfg.connections.keys()
		names.sort()
		problems << 'laravel: QUEUE_CONNECTION is set to "${cfg.default}", which isn\'t a queue connection: use one of [${names.join(' ')}]'
	}
	return Queue{
		shared: &Shared{
			cfg:         cfg
			by_name:     by_name
			by_type:     by_type
			cache:       if isnil(cfg.cache) {
				cache.new(cache.new_memory_store(), '')
			} else {
				cfg.cache
			}
			logger:      if isnil(cfg.logger) { log.default_logger() } else { cfg.logger }
			testing:     cfg.testing
			connections: cfg.connections.clone()
		}
	}, problems
}

fn (q Queue) with(s Settings) Queue {
	if s.connection != '' && s.connection !in q.shared.connections {
		panic('queue: there is no queue connection named "${s.connection}": add it to config.queue.connections')
	}
	return Queue{
		shared:   q.shared
		Settings: s
	}
}

// connection returns the queue, sending to the connection called name.
pub fn (q Queue) connection(name string) Queue {
	return q.with(Settings{
		...q.Settings
		connection: name
	})
}

// on_queue returns the queue, sending to the queue called name.
pub fn (q Queue) on_queue(name string) Queue {
	return Queue{
		shared:   q.shared
		Settings: Settings{
			...q.Settings
			queue: name
		}
	}
}

// delay returns the queue, holding its jobs for d before a worker may run
// them.
pub fn (q Queue) delay(d time.Duration) Queue {
	return Queue{
		shared:   q.shared
		Settings: Settings{
			...q.Settings
			delay: d
			until: none
		}
	}
}

// delay_until returns the queue, holding its jobs until t on the
// application's clock.
pub fn (q Queue) delay_until(t time.Time) Queue {
	return Queue{
		shared:   q.shared
		Settings: Settings{
			...q.Settings
			delay: 0
			until: t
		}
	}
}

// on_group returns the queue, sending its jobs in a message group, which
// FIFO queues run in order.
pub fn (q Queue) on_group(group string) Queue {
	return Queue{
		shared:   q.shared
		Settings: Settings{
			...q.Settings
			group: group
		}
	}
}

// deduplication_id returns the queue, naming its job for FIFO queues,
// which keep only the first of the jobs with one ID.
pub fn (q Queue) deduplication_id(id string) Queue {
	return Queue{
		shared:   q.shared
		Settings: Settings{
			...q.Settings
			deduplication_id: id
		}
	}
}

fn (q Queue) delay_at(ctx context.Context) time.Duration {
	until := q.until or { return q.delay }
	wait := until - date.now(ctx)
	return if wait > 0 { wait } else { 0 }
}

// default_connection names the application's default connection.
pub fn (q Queue) default_connection() string {
	return q.shared.cfg.default
}

// check_connection fails for a connection that isn't one, or can't be
// used.
pub fn (q Queue) check_connection(name string) ! {
	conn := q.shared.connections[name] or {
		return error('queue: there is no queue connection named "${name}": add it to config.queue.connections')
	}
	if conn.driver is UnavailableDriver {
		return conn.driver.err
	}
}

// queue_of returns the queue a connection sends to when a dispatch names
// none, and false for a connection that isn't one.
pub fn (q Queue) queue_of(connection string) (string, bool) {
	conn := q.shared.connections[connection] or { return 'default', false }
	return if conn.queue == '' { 'default' } else { conn.queue }, true
}

// delays reports whether a connection's jobs wait for a worker, which a
// sync connection's don't.
pub fn (q Queue) delays(connection string) bool {
	name, _ := q.route_to(connection, '')
	conn := q.shared.connections[name] or { return false }
	return conn.driver !is SyncDriver
}

// failed returns where the application keeps failed jobs, if it does.
pub fn (q Queue) failed() ?&FailedJobs {
	return q.shared.cfg.failed
}

// dispatch queues a job and returns its ID. Inside a database transaction
// the job is queued once the transaction commits, and never when it rolls
// back. On a sync connection the job runs at once, and dispatch returns its
// error. A Unique job whose lock another holds isn't queued, and its ID is
// empty when that's known at once.
pub fn (q Queue) dispatch[T](ctx context.Context, job T) !string {
	e, options := q.encode[T](job)!
	out := q.routed(ctx, e, options)
	wait := q.delay_at(ctx)
	mut sent := &Sent{}
	db.after_commit(ctx, fn [q, out, wait, mut sent] (ctx context.Context) ! {
		sent.queued = q.send(ctx, out, wait)!
		sent.done = true
	})!
	if sent.done && !sent.queued {
		return ''
	}
	return e.id
}

// Sent is whether a dispatch that wasn't held for its transaction queued
// its job.
@[heap]
struct Sent {
mut:
	done   bool
	queued bool
}

// dispatch_sync runs a job at once, in ctx, and returns its error.
pub fn (q Queue) dispatch_sync[T](ctx context.Context, job T) ! {
	e, options := q.encode[T](job)!
	mut p := new_payload(ctx, e)
	p.debounce_id = ''
	out := Routed{
		p:          p
		options:    options
		connection: 'sync'
		queue:      first(q.queue, options.queue, 'default')
	}
	if q.recorded(out, 0) {
		return
	}
	q.run_once(ctx, out)!
}

// bulk queues jobs of one type together, and returns their IDs. A driver
// that can queues each queue's jobs with one write.
pub fn (q Queue) bulk[T](ctx context.Context, jobs []T) ![]string {
	if q.deduplication_id != '' && jobs.len > 1 {
		return error('queue: the deduplication ID ${q.deduplication_id} would go to ${jobs.len} jobs, and a FIFO queue keeps only the first: dispatch each job with an ID of its own')
	}
	mut all := []Routed{}
	mut ids := []string{}
	for job in jobs {
		e, options := q.encode[T](job)!
		all << q.routed(ctx, e, options)
		ids << e.id
	}
	db.after_commit(ctx, fn [q, all] (ctx context.Context) ! {
		q.push_all(ctx, all)!
	})!
	return ids
}

// Routed is a job on its way to its connection and queue.
struct Routed {
	p          Payload
	options    Options
	connection string
	queue      string
}

fn (q Queue) routed(ctx context.Context, e Encoded, options Options) Routed {
	connection, queue := q.route_to(q.connection, first(q.queue, options.queue))
	mut p := new_payload(ctx, e)
	p.group = q.group
	p.deduplication_id = q.deduplication_id
	return Routed{
		p:          p
		options:    options
		connection: connection
		queue:      queue
	}
}

// route_to picks a job's connection and queue: the dispatch's, or else
// the defaults. In testing every job goes to the default connection.
fn (q Queue) route_to(connection string, name_of_queue string) (string, string) {
	mut name := first(connection, q.shared.cfg.default)
	own := q.shared.connections[name] or { Connection{
		driver: DiscardDriver{}
	} }.queue
	if q.shared.testing {
		name = q.shared.cfg.default
	}
	fallback := q.shared.connections[name] or { Connection{
		driver: DiscardDriver{}
	} }.queue
	return name, first(name_of_queue, own, fallback, 'default')
}

fn first(values ...string) string {
	for v in values {
		if v != '' {
			return v
		}
	}
	return ''
}

fn (q Queue) push_all(ctx context.Context, all []Routed) ! {
	wait := q.delay_at(ctx)
	mut group := []string{}
	mut target := ['', '']
	for job in all {
		if q.recorded(job, wait) {
			continue
		}
		conn := q.shared.connections[job.connection] or {
			return error("queue: the job's connection ${job.connection} isn't a queue connection anymore")
		}
		if job.p.debounce_id != '' || job.p.unique_key != '' || conn.driver is SyncDriver
			|| wait > 0 {
			q.flush(ctx, target, mut group)!
			_ := q.send(ctx, job, wait)!
			continue
		}
		if target != [job.connection, job.queue] {
			q.flush(ctx, target, mut group)!
			target = [job.connection, job.queue]
		}
		mut p := job.p
		p.carry(ctx)!
		group << p.encode()!
	}
	q.flush(ctx, target, mut group)!
}

fn (q Queue) flush(ctx context.Context, target []string, mut group []string) ! {
	if group.len == 0 {
		return
	}
	payloads := group.clone()
	group.clear()
	mut conn := q.shared.connections[target[0]] or { return }
	mut driver := conn.driver
	if mut driver is BulkPusher {
		driver.push_bulk(ctx, target[1], payloads)!
		return
	}
	for payload in payloads {
		driver.push(ctx, target[1], payload, 0)!
	}
}

// send queues a job, and reports false for a Unique job whose lock
// another holds, which it doesn't queue.
fn (q Queue) send(ctx context.Context, job Routed, wait time.Duration) !bool {
	conn := q.shared.connections[job.connection] or {
		return error("queue: the job's connection ${job.connection} isn't a queue connection anymore")
	}
	mut p := job.p
	if !q.claim_unique(ctx, mut p, job.options)! {
		q.skip_unique(ctx, job)
		return false
	}
	if q.recorded(Routed{
		...job
		p: p
	}, wait)
	{
		return true
	}
	mut driver := conn.driver
	if mut driver is SyncDriver {
		q.run_once(ctx, Routed{
			...job
			p: Payload{
				...p
				debounce_id: ''
			}
		})!
		return true
	}
	debounce_id := p.debounce_id
	held, claimed := q.claim_debounce(ctx, mut p, job.options, wait)!
	q.push(ctx, mut driver, job.queue, mut p, held) or {
		if claimed {
			q.release_debounce(ctx, p.job, debounce_id, p.id)
		}
		q.release_unique(ctx, p, job.options)
		return err
	}
	return true
}

fn (q Queue) push(ctx context.Context, mut driver Driver, name string, mut p Payload, wait time.Duration) ! {
	p.carry(ctx)!
	data := p.encode()!
	driver.push(ctx, name, data, wait)!
}

// sizes counts a queue's jobs, and reports false for a driver that can't.
pub fn (q Queue) sizes(ctx context.Context, connection string, name string) !(Sizes, bool) {
	conn := q.shared.connections[connection] or {
		return error('queue: there is no queue connection named "${connection}"')
	}
	mut driver := conn.driver
	if mut driver is Sizer {
		return driver.sizes(ctx, first(name, conn.queue))!, true
	}
	return Sizes{}, false
}

// clear deletes a queue's jobs and returns how many it deleted.
pub fn (q Queue) clear(ctx context.Context, connection string, name string) !i64 {
	conn := q.shared.connections[connection] or {
		return error('queue: there is no queue connection named "${connection}"')
	}
	mut driver := conn.driver
	return driver.clear(ctx, first(name, conn.queue))
}

// encode writes a job for its payload, and returns its options.
fn (q Queue) encode[T](job T) !(Encoded, Options) {
	name := typeof[T]().name
	d := q.shared.by_type[name] or {
		return error("queue: ${name} isn't a job the application knows: add queue.job[${name}]() to laravel.Options.jobs")
	}
	if d.callback {
		return error("queue: ${name} is a callback, not a job: give it to a batch's then, catch or finally, or a chain's catch, with queue.callback")
	}
	data := encode_job(job) or {
		return error("queue: the job ${d.name} couldn't be encoded: ${err.msg()}")
	}
	options := options_of(job)
	unique := unique_key_of(d.name, job)
	if unique != '' && options.debounce_for > 0 {
		return error("queue: ${d.name} is debounced and unique, and a job can't be both")
	}
	mut value := unsafe { nil }
	if d.models.len > 0 {
		value = voidptr(&T{
			...without_model_relations(job)
		})
	}
	return Encoded{
		id:          new_id()
		job:         d.name
		data:        data
		debounce_id: if options.debounce_for > 0 { debounce_id_of(d.name, job) } else { '' }
		unique_key:  unique
		value:       value
	}, options
}

// options returns a queued job's options, which it reads back.
fn (q Queue) options(name string, data string) Options {
	d := q.shared.by_name[name] or { return Options{} }
	if !d.has_options {
		return Options{}
	}
	decoded := d.decode(context.background(), data, false) or { return Options{} }
	return decoded.options
}

// definition returns the job type a payload names.
pub fn (q Queue) definition(name string) ?Definition {
	return q.shared.by_name[name] or { return none }
}

// definition_of returns the definition of a job type, if the application
// lists it.
pub fn (q Queue) definition_of[T]() ?Definition {
	return q.shared.by_type[typeof[T]().name] or { return none }
}
