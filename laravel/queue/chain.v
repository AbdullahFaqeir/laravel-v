module queue

import context
import time
import laravel.db
import laravel.jinja

// Step is one entry of a chain or a batch: a job, made with queue.step, a
// batch inside a chain, made with PendingBatch.step, or a chain inside a
// batch, made with Chain.step. V's lists hold one type, so each job goes
// in through step:
//
//	queue.chain(queue.step(ProcessPodcast{id: 7}), queue.step(OptimizePodcast{id: 7})).dispatch(r)!
pub struct Step {
	encode fn (q Queue) !Encoded = unsafe { nil }
	batch  ?&PendingBatch
	chain  ?&Chain
}

// step makes a job an entry of a chain or a batch.
pub fn step[T](job T) Step {
	return Step{
		encode: fn [job] [T](q Queue) !Encoded {
			e, _ := q.encode[T](job)!
			return e
		}
	}
}

// Callback is a batch's then, catch or finally callback, or a chain's
// catch callback, made with queue.callback: a value of a type listed with
// queue.job whose methods the batch or chain calls on a worker.
pub struct Callback {
	type_name   string
	has_then    bool
	has_catch   bool
	has_finally bool
	encode      fn (q Queue) !Encoded = unsafe { nil }
}

// callback makes a value with then, catch or finally methods a callback.
pub fn callback[T](c T) Callback {
	mut cb := Callback{
		type_name: typeof[T]().name
		encode:    fn [c] [T](q Queue) !Encoded {
			return q.encode_callback[T](c)
		}
	}
	$if T is BatchThen {
		cb = Callback{
			...cb
			has_then: true
		}
	}
	$if T is BatchCatch {
		cb = Callback{
			...cb
			has_catch: true
		}
	}
	$if T is BatchFinally {
		cb = Callback{
			...cb
			has_finally: true
		}
	}
	return cb
}

// encode_callback writes a callback for a batch's or a chain's options.
fn (q Queue) encode_callback[T](c T) !Encoded {
	name := typeof[T]().name
	d := q.shared.by_type[name] or {
		return error("queue: ${name} isn't a callback the application knows: add queue.job[${name}]() to laravel.Options.jobs")
	}
	if !d.callback {
		return error('queue: ${name} is a job, not a callback: give it to a chain or a batch with queue.step')
	}
	data := encode_job(c) or {
		return error("queue: the callback ${d.name} couldn't be encoded: ${err.msg()}")
	}
	return Encoded{
		id:   new_id()
		job:  d.name
		data: data
	}
}

// Link is one step of a stored chain: a job or a batch.
struct Link {
	job   ?Encoded
	batch ?&BatchSpec
}

// member_id is the ID the link has as a member of a batch.
fn (l Link) member_id() string {
	if j := l.job {
		return j.id
	}
	if b := l.batch {
		return b.id
	}
	return ''
}

// ChainSpec is the rest of a chain, which runs after the job that holds
// it.
struct ChainSpec {
mut:
	jobs       []Link
	connection string
	queue      string
	group      string
	catch      []Encoded
}

fn (c ChainSpec) is_zero() bool {
	return c.jobs.len == 0 && c.connection == '' && c.queue == '' && c.group == ''
		&& c.catch.len == 0
}

fn (c ChainSpec) member_ids() []string {
	return c.jobs.map(it.member_id())
}

// Chain is jobs that run one after another, each once the one before it
// succeeded, as Laravel's Bus::chain: queue.chain makes one.
pub struct Chain {
	settings ?Settings
	steps    []Step
	catches  []Callback
}

// chain makes a chain of steps, which its dispatch sends to the queue of
// the context it gets.
pub fn chain(steps ...Step) Chain {
	return Chain{
		steps: steps
	}
}

// chain makes a chain of steps that goes to this queue's connection and
// queue.
pub fn (q Queue) chain(steps ...Step) Chain {
	return Chain{
		settings: q.Settings
		steps:    steps
	}
}

// then returns a copy of the chain with steps after its own.
pub fn (c Chain) then(steps ...Step) Chain {
	mut all := c.steps.clone()
	all << steps
	return Chain{
		...c
		steps: all
	}
}

// catch returns a copy of the chain whose callbacks run when one of its
// jobs fails for good: their catch methods get no batch.
pub fn (c Chain) catch(callbacks ...Callback) Chain {
	mut all := c.catches.clone()
	all << callbacks
	return Chain{
		...c
		catches: all
	}
}

fn (c Chain) settings_or() Settings {
	return c.settings or { Settings{} }
}

fn (c Chain) with_settings(s Settings) Chain {
	return Chain{
		...c
		settings: s
	}
}

pub fn (c Chain) on_connection(name string) Chain {
	return c.with_settings(Settings{
		...c.settings_or()
		connection: name
	})
}

pub fn (c Chain) on_queue(name string) Chain {
	return c.with_settings(Settings{
		...c.settings_or()
		queue: name
	})
}

pub fn (c Chain) on_group(group string) Chain {
	return c.with_settings(Settings{
		...c.settings_or()
		group: group
	})
}

pub fn (c Chain) delay(d time.Duration) Chain {
	return c.with_settings(Settings{
		...c.settings_or()
		delay: d
		until: none
	})
}

pub fn (c Chain) delay_until(t time.Time) Chain {
	return c.with_settings(Settings{
		...c.settings_or()
		delay: 0
		until: t
	})
}

// step makes the chain an entry of a batch, whose jobs run in order as one
// member of the batch.
pub fn (c Chain) step() Step {
	return Step{
		chain: &Chain{
			...c
		}
	}
}

// in returns the queue a dispatch from ctx uses, with settings.
fn in_queue(ctx context.Context, settings ?Settings, function string) Queue {
	q := of(ctx, function)
	s := settings or { return q }
	return q.with(s)
}

// dispatch queues the chain's first job, and returns its ID. Inside a
// database transaction it is queued once the transaction commits.
pub fn (c Chain) dispatch(ctx context.Context) !string {
	q := in_queue(ctx, c.settings, 'a queue.chain dispatch')
	built := c.build(q)!
	if built.jobs.len == 0 {
		return ''
	}
	mut id := ''
	if j := built.jobs[0].job {
		id = j.id
	} else if b := built.jobs[0].batch {
		q.deduplicates(b.jobs.len)!
	}
	wait := q.delay_at(ctx)
	db.after_commit(ctx, fn [q, built, wait] (ctx context.Context) ! {
		q.dispatch_chain(ctx, built, '', wait)!
	})!
	return id
}

fn (q Queue) deduplicates(n int) ! {
	if q.deduplication_id != '' && n > 1 {
		return error('queue: the deduplication ID ${q.deduplication_id} would go to ${n} jobs, and a FIFO queue keeps only the first: dispatch each job with an ID of its own')
	}
}

fn (c Chain) build(q Queue) !ChainSpec {
	links := q.links(c.steps)!
	mut built := ChainSpec{
		jobs:       links
		connection: q.connection
		queue:      q.queue
		group:      q.group
	}
	for cb in c.catches {
		if !cb.has_catch {
			return error("queue: the chain's catch callback ${cb.type_name} has no catch method")
		}
		built.catch << cb.encode(q)!
	}
	return built
}

// links writes a chain's steps: jobs and batches.
fn (q Queue) links(steps []Step) ![]Link {
	mut links := []Link{cap: steps.len}
	for s in steps {
		if b := s.batch {
			spec := b.build(q.adopt(b.settings))!
			links << Link{
				batch: spec
			}
		} else if _ := s.chain {
			return error("queue: a chain can't hold another chain: add its steps with then")
		} else {
			links << Link{
				job: s.encode(q)!
			}
		}
	}
	return links
}

// members writes a batch's steps: each job, or chain, is one member.
fn (q Queue) members(steps []Step) ![]ChainSpec {
	mut members := []ChainSpec{cap: steps.len}
	for s in steps {
		if c := s.chain {
			members << c.build(q.adopt(c.settings))!
			continue
		}
		members << ChainSpec{
			jobs: q.links([s])!
		}
	}
	return members
}

// adopt returns the queue with settings of a step's own, when it has
// them.
fn (q Queue) adopt(settings ?Settings) Queue {
	s := settings or { return Queue{
		shared: q.shared
	} }
	return q.with(s)
}

// dispatch_chain sends a chain's first step: a job, with the rest of the
// chain, or a batch, which continues the chain when it finishes.
fn (q Queue) dispatch_chain(ctx context.Context, c ChainSpec, batch string, wait time.Duration) ! {
	if c.jobs.len == 0 {
		return
	}
	head := c.jobs[0]
	rest := ChainSpec{
		...c
		jobs: c.jobs[1..].clone()
	}
	if b := head.batch {
		mut spec := BatchSpec{
			...*b
			group: first(b.group, c.group)
		}
		spec.options = BatchOptions{
			...spec.options
			next: &ChainSpec{
				...rest
			}
		}
		q.dispatch_batch(ctx, &spec, wait)!
		return
	}
	e := head.job or { return }
	mut p := new_payload(ctx, e)
	if batch != '' {
		// A batch waits for each of its jobs, so its jobs aren't unique.
		p.unique_key = ''
	}
	p.deduplication_id = q.deduplication_id
	p.chain = rest
	p.batch = batch
	p.group = c.group
	options := q.options(e.job, e.data)
	connection, name := q.route_to(c.connection, first(c.queue, options.queue))
	if connection !in q.shared.connections {
		return error("queue: the chain's connection ${connection} isn't a queue connection anymore")
	}
	_ := q.send(ctx, Routed{
		p:          p
		options:    options
		connection: connection
		queue:      name
	}, wait)!
}

// The JSON of chains and batches, in the Go port's field order.

fn encoded_value(e Encoded) jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('id'), jinja.from_str(e.id))
	m.insert(jinja.from_str('job'), jinja.from_str(e.job))
	m.insert(jinja.from_str('data'), jinja.from_json(e.data) or { jinja.none_value })
	if e.debounce_id != '' {
		m.insert(jinja.from_str('debounce_id'), jinja.from_str(e.debounce_id))
	}
	if e.unique_key != '' {
		m.insert(jinja.from_str('unique_key'), jinja.from_str(e.unique_key))
	}
	return jinja.from_map(m)
}

fn encoded_from(v jinja.Value) Encoded {
	return Encoded{
		id:          field_str(v, 'id')
		job:         field_str(v, 'job')
		data:        jinja.marshal(field(v, 'data'), jinja.MarshalOptions{}) or { 'null' }
		debounce_id: field_str(v, 'debounce_id')
		unique_key:  field_str(v, 'unique_key')
	}
}

fn encoded_list(list []Encoded) jinja.Value {
	return jinja.from_seq(list.map(encoded_value(it)))
}

fn encoded_list_from(v jinja.Value) []Encoded {
	mut out := []Encoded{}
	if v.kind() != .seq {
		return out
	}
	for item in v.try_iter() or { return out } {
		out << encoded_from(item)
	}
	return out
}

fn chain_value(c ChainSpec) jinja.Value {
	mut m := jinja.new_value_map()
	if c.jobs.len > 0 {
		mut links := []jinja.Value{}
		for l in c.jobs {
			mut lm := jinja.new_value_map()
			if j := l.job {
				lm.insert(jinja.from_str('job'), encoded_value(j))
			}
			if b := l.batch {
				lm.insert(jinja.from_str('batch'), batch_value(b))
			}
			links << jinja.from_map(lm)
		}
		m.insert(jinja.from_str('jobs'), jinja.from_seq(links))
	}
	for key, value in {
		'connection': c.connection
		'queue':      c.queue
		'group':      c.group
	} {
		if value != '' {
			m.insert(jinja.from_str(key), jinja.from_str(value))
		}
	}
	if c.catch.len > 0 {
		m.insert(jinja.from_str('catch'), encoded_list(c.catch))
	}
	return jinja.from_map(m)
}

fn chain_from(v jinja.Value) ChainSpec {
	mut c := ChainSpec{
		connection: field_str(v, 'connection')
		queue:      field_str(v, 'queue')
		group:      field_str(v, 'group')
		catch:      encoded_list_from(field(v, 'catch'))
	}
	jobs := field(v, 'jobs')
	if jobs.kind() == .seq {
		for item in jobs.try_iter() or { return c } {
			j := field(item, 'job')
			if j.kind() == .map {
				c.jobs << Link{
					job: encoded_from(j)
				}
				continue
			}
			b := field(item, 'batch')
			if b.kind() == .map {
				c.jobs << Link{
					batch: batch_from(b)
				}
			}
		}
	}
	return c
}

