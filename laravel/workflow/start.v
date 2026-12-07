module workflow

import context
import time
import x.json2
import laravel.date
import laravel.db
import laravel.event
import laravel.jinja
import laravel.log
import laravel.queue
import laravel.str

// PendingStart configures queue placement, initial delay, attributes,
// claimed tokens and purge behavior before starting a workflow run with
// PendingStart.start or PendingStart.start_once. Each method returns a
// modified copy, so a PendingStart can be shared safely:
//
//	id := workflow.on_connection('redis').on_queue('workflows').delay(time.hour).start(ctx, workflows.OnboardUser{user_id: user.id})!
//
// The chosen connection and queue apply to every advance of the run.
pub struct PendingStart {
	connection string
	queue      string
	delay      time.Duration
	at         time.Time
	attributes map[string]string
	tokens     []string
	purge      bool
}

// on_connection returns a PendingStart whose advance jobs use the queue
// connection named name instead of the default connection.
pub fn on_connection(name string) PendingStart {
	return PendingStart{}.on_connection(name)
}

// on_queue returns a PendingStart whose advance jobs use the queue named
// name.
pub fn on_queue(name string) PendingStart {
	return PendingStart{}.on_queue(name)
}

// delay returns a PendingStart that delays the run's first advance by d.
pub fn delay(d time.Duration) PendingStart {
	return PendingStart{}.delay(d)
}

// delay_until returns a PendingStart that schedules the run's first
// advance at time t.
pub fn delay_until(t time.Time) PendingStart {
	return PendingStart{}.delay_until(t)
}

// attribute returns a PendingStart with the given initial label, as
// PendingStart.attribute does.
pub fn attribute(name string, value string) PendingStart {
	return PendingStart{}.attribute(name, value)
}

// purge_when_finished returns a PendingStart that deletes the run's
// payload data upon completion, as PendingStart.purge_when_finished does.
pub fn purge_when_finished() PendingStart {
	return PendingStart{}.purge_when_finished()
}

// claim_token returns a PendingStart whose run owns token from its start,
// as PendingStart.claim_token does.
pub fn claim_token(token string) PendingStart {
	return PendingStart{}.claim_token(token)
}

fn (p PendingStart) copy() PendingStart {
	return PendingStart{
		...p
		attributes: p.attributes.clone()
		tokens:     p.tokens.clone()
	}
}

// on_connection returns a copy of p whose advance jobs use the queue
// connection named name instead of the default connection.
pub fn (p PendingStart) on_connection(name string) PendingStart {
	return PendingStart{
		...p.copy()
		connection: name
	}
}

// on_queue returns a copy of p whose advance jobs use the queue named
// name instead of the workflow's or connection's default queue.
pub fn (p PendingStart) on_queue(name string) PendingStart {
	return PendingStart{
		...p.copy()
		queue: name
	}
}

// delay returns a copy of p that delays the run's first advance by d.
pub fn (p PendingStart) delay(d time.Duration) PendingStart {
	return PendingStart{
		...p.copy()
		delay: d
		at:    time.Time{}
	}
}

// delay_until returns a copy of p that schedules the run's first advance
// at t.
pub fn (p PendingStart) delay_until(t time.Time) PendingStart {
	return PendingStart{
		...p.copy()
		delay: 0
		at:    t
	}
}

// attribute returns a copy of p with the label name set to value so
// workflow:list --attribute can find the run. Workflows can update labels
// later with Run.set_attribute. Keep attribute values short and free of
// secrets because they persist for the lifetime of the run.
pub fn (p PendingStart) attribute(name string, value string) PendingStart {
	mut attributes := p.attributes.clone()
	attributes[name] = value
	return PendingStart{
		...p.copy()
		attributes: attributes
	}
}

// claim_token returns a copy of p whose run owns token from its start, so
// the values that resume gives the token before the run reaches its wait
// are kept for the run. For example, a step might ask a payment gateway
// to charge a card, and the gateway's webhook might arrive before the
// step returns. Without the claim, no run owns the token until the run
// reaches wait_for, so the webhook's resume finds no run:
//
//	id := workflow.claim_token(workflows.charged(order.id).name).start(r, workflows.ChargeOrder{order_id: order.id})!
//
// Starting fails with a TokenOwnedError if an unfinished run already owns
// the token. Call claim_token once for each token.
pub fn (p PendingStart) claim_token(token string) PendingStart {
	mut tokens := p.tokens.clone()
	tokens << token
	return PendingStart{
		...p.copy()
		tokens: tokens
	}
}

// purge_when_finished returns a copy of p that deletes the run's input,
// context, output, and step outputs and errors once the run completes,
// fails, or is cancelled. The run keeps its ID, status, attributes, and
// step names and timestamps for auditing, but a purged failed run cannot
// be retried. Use it for workflows handling sensitive data that must not
// remain in storage.
pub fn (p PendingStart) purge_when_finished() PendingStart {
	return PendingStart{
		...p.copy()
		purge: true
	}
}

// start saves a new run of w, enqueues its first advance, and returns its
// RunID, as the module's start does. It panics if ctx carries no
// application.
pub fn (p PendingStart) start[W](ctx context.Context, w W) !RunID {
	started := p.start_run(ctx, '', w)!
	return started.id
}

// start_once starts a run of w unless an unfinished run already holds
// key, as the module's start_once does. It returns an error if key is
// empty and panics if ctx carries no application.
pub fn (p PendingStart) start_once[W](ctx context.Context, key string, w W) !Started {
	if key == '' {
		return error('workflow: start_once needs a key, such as expenses.42')
	}
	return p.start_run(ctx, key, w)
}

// start saves a new run of w, enqueues its first advance job, and returns
// its RunID:
//
//	id := workflow.start(r, workflows.OnboardUser{user_id: user.id})!
//
// The run captures the context values of ctx (such as the active tenant)
// and restores them on every advance. Inside a database transaction, the
// run starts after the transaction commits and is discarded if it rolls
// back. start panics if ctx carries no application.
pub fn start[W](ctx context.Context, w W) !RunID {
	return PendingStart{}.start(ctx, w)
}

// start_once starts a run of w unless an unfinished run already holds
// key, preventing duplicate runs from double submissions. A run holds key
// until it completes, fails, or is cancelled:
//
//	started := workflow.start_once(r, 'expenses.${id}', workflows.ApproveExpense{expense_id: id})!
//	if started.outcome == .existing {
//		// The expense is already waiting for approval...
//	}
//
// Inside a database transaction, start_once defers creation until commit
// and returns .on_commit. start_once panics if ctx carries no
// application.
pub fn start_once[W](ctx context.Context, key string, w W) !Started {
	return PendingStart{}.start_once(ctx, key, w)
}

// Started reports the RunID and StartOutcome of a start_once call.
pub struct Started {
pub:
	// id is the new run's ID, the existing run's ID holding the key, or
	// the pending run's ID when deferred until transaction commit.
	id RunID
	// outcome indicates whether the run was created, deduplicated, or
	// deferred.
	outcome StartOutcome
}

// StartOutcome describes what start_once did with a start request.
pub enum StartOutcome {
	none
	// new indicates that a new run was saved and its first advance was
	// enqueued.
	new
	// existing indicates that an unfinished run already held the unique
	// key, so no new run was created.
	existing
	// on_commit indicates that creation waits for the active database
	// transaction on ctx to commit.
	on_commit
}

// str returns the outcome as the Go port names it: new, existing or
// on_commit.
pub fn (o StartOutcome) str() string {
	return match o {
		.none { '' }
		.new { 'new' }
		.existing { 'existing' }
		.on_commit { 'on_commit' }
	}
}

@[heap]
struct StartState {
mut:
	started Started
}

fn (p PendingStart) start_run[W](ctx context.Context, key string, w W) !Started {
	mut workflows := from_function(ctx, 'workflow.start')
	fresh := workflows.new_run_of(ctx, w, p)!
	unique := NewRun{
		...fresh
		unique: key
	}
	mut faked := false
	if f := workflows.starts {
		faked = f.records(unique.workflow)
	}
	mut state := &StartState{}
	input := unique.input
	db.after_commit(ctx, fn [mut workflows, unique, faked, mut state, input] (ctx context.Context) ! {
		if faked {
			if mut f := workflows.starts {
				f.record(Recorded{
					name:       unique.workflow
					input:      input
					connection: unique.connection
					queue:      unique.queue
					attributes: unique.attributes.clone()
					unique:     unique.unique
					wake_at:    unique.wake_at
				})
			}
			state.started = Started{
				id:      unique.id
				outcome: .new
			}
			return
		}
		existing := workflows.store.create(ctx, unique) or {
			if err is TokenOwnedError {
				return TokenOwnedError{
					token:    err.token
					owner:    err.owner
					workflow: unique.workflow
				}
			}
			return err
		}
		if existing != '' {
			state.started = Started{
				id:      existing
				outcome: .existing
			}
			return
		}
		state.started = Started{
			id:      unique.id
			outcome: .new
		}
		workflows.schedule(ctx, unique.id, unique.connection, unique.queue, unique.wake_at)!
	})!
	if state.started.outcome == .none {
		return Started{
			id:      fresh.id
			outcome: .on_commit
		}
	}
	return state.started
}

// new_run_of returns the run that starting w saves.
fn (w &Workflows) new_run_of[W](ctx context.Context, workflow W, p PendingStart) !NewRun {
	d := w.definition_of_type(typeof[W]().name)!
	input := json2.encode(workflow)
	carried := encode_context(ctx)!
	q := queue.from(ctx)
	connection := if p.connection != '' { p.connection } else { q.default_connection() }
	own, ok := q.queue_of(connection)
	if !ok {
		return error("workflow: the queue connection `${connection}` isn't defined")
	}
	now := date.now(ctx)
	mut wake_at := now
	if !is_zero(p.at) && p.at > now {
		wake_at = p.at
	} else if p.delay > 0 {
		wake_at = now.add(p.delay)
	}
	queue_name := first_of([p.queue, d.options.queue, own, 'default'])
	return NewRun{
		id:         RunID(str.uuid7())
		workflow:   d.name
		input:      input
		context:    carried
		connection: connection
		queue:      queue_name
		created_at: now
		wake_at:    wake_at
		attributes: p.attributes.clone()
		purge:      p.purge
		tokens:     p.tokens.clone()
	}
}

fn first_of(values []string) string {
	for v in values {
		if v != '' {
			return v
		}
	}
	return ''
}

// save stores a new run of workflow without enqueueing its first advance
// and returns its RunID. The run owns tokens from its start, as
// claim_token makes it. Tests such as workflowtest use save together with
// Workflows.advance to step through a run by hand.
pub fn (mut w Workflows) save[W](ctx context.Context, workflow W, tokens []string) !RunID {
	fresh := w.new_run_of(ctx, workflow, PendingStart{
		tokens: tokens
	})!
	w.store.create(ctx, fresh)!
	return fresh.id
}

// resume gives value to the run that owns token and enqueues its next
// advance if it waits for the value:
//
//	resumed := workflow.resume(r, workflows.decision(expense_id), workflows.Decision.approved)!
//
// A run owns a token from when it first waits for the token with wait_for,
// wait_within or inbox, or from its start when the start claims the token
// with claim_token, until it completes, fails, or is cancelled. The run
// keeps the values it's given in the order they arrived: a wait takes the
// first, and an inbox reads them all. When no unfinished run owns the
// token, such as after the run moved on and finished, resume keeps
// nothing and returns .not_found, so a value never reaches a run it wasn't
// sent to. Inside a database transaction, resume defers delivery until
// commit and returns .on_commit.
//
// A token is an identifier, not a secret. Authorize the caller or use a
// signed URL before calling resume. resume panics if ctx carries no
// application.
pub fn resume[T](ctx context.Context, t Token[T], value T) !ResumeOutcome {
	encoded := json2.encode(value)
	mut w := from_function(ctx, 'workflow.resume')
	return w.resume(ctx, t.name, encoded)
}

// ResumeOutcome reports what resume did.
pub enum ResumeOutcome {
	// delivered indicates that the run owning the token keeps the value,
	// and its next advance was enqueued if it was waiting for it.
	delivered
	// not_found indicates that no unfinished run owns the token, so the
	// value went nowhere.
	not_found
	// on_commit indicates that delivery waits for the active database
	// transaction on ctx to commit.
	on_commit
}

// str returns the outcome as the Go port names it: delivered, not_found
// or on_commit.
pub fn (r ResumeOutcome) str() string {
	return match r {
		.delivered { 'delivered' }
		.not_found { 'not_found' }
		.on_commit { 'on_commit' }
	}
}

@[heap]
struct ResumeState {
mut:
	outcome ResumeOutcome = .on_commit
}

// resume gives the JSON value to the run that owns token, as the module's
// resume does.
pub fn (mut w Workflows) resume(ctx context.Context, token string, value string) !ResumeOutcome {
	mut state := &ResumeState{}
	db.after_commit(ctx, fn [mut w, token, value, mut state] (ctx context.Context) ! {
		resumed := w.store.resume(ctx, token, value)!
		if resumed.owner == '' {
			state.outcome = .not_found
			return
		}
		state.outcome = .delivered
		if !resumed.due {
			return
		}
		found := w.store.find(ctx, resumed.owner)!
		if !found.found {
			return
		}
		w.schedule(ctx, resumed.owner, found.run.connection, found.run.queue, time.Time{})!
	})!
	return state.outcome
}

// find loads the RunInfo of the run id with its recorded steps, with
// found false if no run has the ID. RunInfo.json encodes it for progress
// endpoints:
//
//	info, found := workflow.find(r, id)!
//	if !found {
//		return web.abort(404)
//	}
//	return web.json(info.json())
//
// find panics if ctx carries no application.
pub fn find(ctx context.Context, id RunID) !(RunInfo, bool) {
	mut w := from_function(ctx, 'workflow.find')
	return w.find(ctx, id)
}

pub fn (mut w Workflows) find(ctx context.Context, id RunID) !(RunInfo, bool) {
	found := w.store.find(ctx, id)!
	if !found.found {
		return RunInfo{}, false
	}
	entries := w.store.entries(ctx, id)!
	return new_run_info(found.run, entries), true
}

// waiting_for returns the run that's waiting for a value of token now
// with a wait or an inbox, with found false when none is. A run that owns
// the token but hasn't reached its wait yet isn't returned. A route may
// check the run before it resumes the token, such as to confirm that the
// signed-in user may decide on the expense the run is for.
//
// waiting_for panics if ctx carries no application.
pub fn waiting_for(ctx context.Context, token string) !(RunInfo, bool) {
	mut w := from_function(ctx, 'workflow.waiting_for')
	waiter := w.store.waiting(ctx, token)!
	if !waiter.found {
		return RunInfo{}, false
	}
	return w.find(ctx, waiter.id)
}

// cancel marks run id as cancelled so it will not advance again, and
// dispatches RunCancelled. Any step currently running finishes, but no
// later step starts. The reason, which may be empty, is stored as
// RunInfo.error and included in RunCancelled:
//
//	cancelled := workflow.cancel(ctx, id, 'the customer closed their account')!
//
// cancel returns false if the run does not exist or has already ended. It
// panics if ctx carries no application.
pub fn cancel(ctx context.Context, id RunID, reason string) !bool {
	mut w := from_function(ctx, 'workflow.cancel')
	found := w.store.find(ctx, id)!
	if !found.found || found.run.status.ended() {
		return false
	}
	if !w.store.cancel(ctx, id, reason, date.now(ctx))! {
		return false
	}
	emit(restore_context(ctx, found.run.context), RunCancelled{
		run_id:   id
		workflow: found.run.workflow
		reason:   reason
	})
	return true
}

// Recorder captures workflow starts in tests instead of persisting and
// executing them, such as workflowtest's fake.
pub interface Recorder {
mut:
	// records reports whether this recorder should intercept starts of the
	// workflow called name.
	records(name string) bool
	// record stores a captured start.
	record(start Recorded)
}

// Recorded holds the metadata of a workflow start captured by a Recorder.
pub struct Recorded {
pub:
	// name is the workflow's registered name.
	name string
	// input is the workflow value passed to start or start_once, as JSON.
	input string
	// connection is the queue connection chosen for the run.
	connection string
	// queue is the queue name chosen for the run.
	queue string
	// attributes holds the initial labels set on the run.
	attributes map[string]string
	// unique is the start_once deduplication key, or empty for start.
	unique string
	// wake_at is the scheduled time of the run's first advance.
	wake_at time.Time
}

// fake installs r to capture workflow starts instead of persisting and
// running them. It returns false without making changes if a fake is
// already installed.
pub fn (mut w Workflows) fake(r Recorder) bool {
	w.mu.@lock()
	defer {
		w.mu.unlock()
	}
	if _ := w.starts {
		return false
	}
	w.starts = r
	return true
}

// unfake removes the fake that fake installed.
pub fn (mut w Workflows) unfake() {
	w.mu.@lock()
	w.starts = none
	w.mu.unlock()
}

// encode_context returns the context values a run starts with, as its
// store keeps them.
fn encode_context(ctx context.Context) !string {
	logged, hidden := log.carry(ctx) or {
		return error("workflow: the run couldn't carry its context: ${err.msg()}")
	}
	mut parts := []string{}
	if logged != '' {
		parts << '"logged":' + logged
	}
	if hidden != '' {
		parts << '"hidden":' + hidden
	}
	return '{' + parts.join(',') + '}'
}

// restore_context returns ctx with the context values a run started with
// in place of its own.
fn restore_context(ctx context.Context, encoded string) context.Context {
	if encoded == '' || encoded == '{}' {
		return ctx
	}
	logged := raw_member(encoded, 'logged')
	hidden := raw_member(encoded, 'hidden')
	return log.restore(ctx, logged, hidden) or {
		report(ctx, error("workflow: the run's context values couldn't be read: ${err.msg()}"))
		return ctx
	}
}

// raw_member returns the JSON of the member name of the JSON object
// encoded, or ''.
fn raw_member(encoded string, name string) string {
	object := jinja.from_json(encoded) or { return '' }
	if object.kind() != .map {
		return ''
	}
	member := object.get_item(jinja.from_str(name)) or { return '' }
	if member.is_none() || member.is_undefined() {
		return ''
	}
	return jinja.marshal(member) or { '' }
}

// emit dispatches a workflow event, and reports a listener's error or
// panic.
fn emit[E](ctx context.Context, e E) {
	dispatch_safely(ctx, typeof[E]().name, fn [e] [E](ctx context.Context) ! {
		event.dispatch(ctx, e)!
	})
}

fn dispatch_safely(ctx context.Context, name string, dispatch fn (ctx context.Context) !) {
	defer {
		if msg := recover() {
			report(ctx, error('workflow: a listener of ${name} panicked: ${msg}'))
		}
	}
	dispatch(ctx) or { report(ctx, err) }
}

// report reports err as the application ctx carries reports the errors
// that are its fault: in its log, at the error level, and to its report
// hook.
fn report(ctx context.Context, err IError) {
	log.report(ctx, log.from(ctx).in_package('laravel/workflow'), err, log.attr('type', err.type_name()))
}
