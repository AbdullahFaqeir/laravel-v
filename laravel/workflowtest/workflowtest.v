// Module workflowtest tests durable workflows, after the Go port's
// workflowtest: it fakes starts with a Fake, drives runs step by step
// with start and Run, and verifies custom workflow stores with
// store_contract.
//
// Install a fake with new to record workflow starts without persisting or
// running them:
//
//	fn test_registering_starts_onboarding() {
//		client := laraveltest.new(bootstrap.options())
//		started := workflowtest.new(client.context())
//
//		client.post('/register', form).assert_redirect('/dashboard')
//
//		started.assert_started_matching[workflows.OnboardUser](fn (w workflows.OnboardUser) bool {
//			return w.user_id == 1
//		})
//	}
//
// To test a workflow's own steps, sleeps and tokens, start it with start
// and advance it with Run.advance or resume:
//
//	fn test_onboarding_completes_after_a_delay() {
//		client := laraveltest.new(bootstrap.options())
//		mut run := workflowtest.start(client, workflows.OnboardUser{user_id: 1})
//		run.assert_sleeping()
//
//		client.travel(3 * 24 * time.hour)
//		run.advance().assert_completed()
//	}
//
// A failed assertion panics with its message, which fails the test.
module workflowtest

import context
import sync
import x.json2
import laravel.workflow

// Fake records the workflow runs an application starts in place of
// persisting and running them. new makes and installs one. It's safe for
// concurrent use.
@[heap]
pub struct Fake {
	only   []string
	except []string
mut:
	mu       &sync.Mutex = sync.new_mutex()
	recorded []workflow.Recorded
}

// Options say which workflows a fake records, by their registered names:
// see name_of.
@[params]
pub struct Options {
pub:
	// only records just these workflows; the others start and run as
	// usual.
	only []string
	// except starts and runs these workflows as usual, and records the
	// rest.
	except []string
}

// name_of returns the registered name of the workflow type W, for
// Options:
//
//	workflowtest.new(ctx, only: [workflowtest.name_of[OnboardUser]()])
pub fn name_of[W]() string {
	return workflow.name_of[W]()
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. Inside a database transaction, a start
// is recorded only once the transaction commits. It panics when ctx
// carries no application, or the application has a workflow fake already.
pub fn new(ctx context.Context, opts Options) &Fake {
	mut w := workflow.workflows_of(ctx) or {
		panic('workflowtest: new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{
		only:   opts.only.clone()
		except: opts.except.clone()
	}
	if !w.fake(workflow.Recorder(f)) {
		panic('workflowtest: the application already has a workflow fake; keep the fake that new returned the first time, and assert on it')
	}
	return f
}

// records reports whether f records the runs of the workflow called name,
// as its options say.
pub fn (f &Fake) records(name string) bool {
	return (f.only.len == 0 || name in f.only) && name !in f.except
}

// record keeps a start.
pub fn (mut f Fake) record(start workflow.Recorded) {
	mut m := f.mu
	m.lock()
	f.recorded << start
	m.unlock()
}

// starts returns every recorded start, in the order they started.
pub fn (f &Fake) starts() []workflow.Recorded {
	mut m := f.mu
	m.lock()
	defer {
		m.unlock()
	}
	return f.recorded.clone()
}

// started returns the recorded workflows of type W, in the order they
// started.
pub fn (f &Fake) started[W]() []W {
	name := name_of[W]()
	mut started := []W{}
	for start in f.starts() {
		if start.name != name {
			continue
		}
		started << json2.decode[W](start.input) or {
			panic('workflowtest: a start of ${name} doesn\'t decode as ${typeof[W]().name}: ${err.msg()}')
		}
	}
	return started
}

// assert_started fails unless a workflow of type W was started.
pub fn (f &Fake) assert_started[W]() {
	if f.started[W]().len > 0 {
		return
	}
	panic('workflowtest: expected a run of ${name_of[W]()} to start, but none did. Started: ${f.names()}')
}

// assert_started_matching fails unless a started workflow of type W
// matches:
//
//	started.assert_started_matching[OnboardUser](fn (w OnboardUser) bool { return w.user_id == 1 })
pub fn (f &Fake) assert_started_matching[W](matches fn (W) bool) {
	started := f.started[W]()
	for w in started {
		if matches(w) {
			return
		}
	}
	if started.len > 0 {
		panic('workflowtest: expected a run of ${name_of[W]()} that matches, but none of the ${started.len} started matches')
	}
	panic('workflowtest: expected a run of ${name_of[W]()} to start, but none did. Started: ${f.names()}')
}

// assert_started_times fails unless workflows of type W were started
// exactly times times.
pub fn (f &Fake) assert_started_times[W](times int) {
	started := f.started[W]().len
	if started != times {
		panic('workflowtest: expected ${times} runs of ${name_of[W]()} to start, but ${started} did. Started: ${f.names()}')
	}
}

// assert_not_started fails when a workflow of type W was started.
pub fn (f &Fake) assert_not_started[W]() {
	found := f.started[W]().len
	if found > 0 {
		panic('workflowtest: expected no run of ${name_of[W]()} to start, but ${found} did')
	}
}

// assert_not_started_matching fails when a started workflow of type W
// matches.
pub fn (f &Fake) assert_not_started_matching[W](matches fn (W) bool) {
	found := f.started[W]().filter(matches(it)).len
	if found > 0 {
		panic('workflowtest: expected no run of ${name_of[W]()} to start, but ${found} did')
	}
}

// assert_nothing_started fails when any workflow was started.
pub fn (f &Fake) assert_nothing_started() {
	if f.starts().len > 0 {
		panic('workflowtest: expected no runs to start. Started: ${f.names()}')
	}
}

fn (f &Fake) names() string {
	starts := f.starts()
	if starts.len == 0 {
		return 'nothing'
	}
	return starts.map('${it.name} on ${it.connection}:${it.queue}').join(', ')
}

// Contexts is what start drives a run with: a test client, whose context
// method gives each advance a fresh context of the application.
pub interface Contexts {
	context() context.Context
}

// RunOptions configure how start runs a workflow.
@[params]
pub struct RunOptions {
pub:
	// steps substitutes the JSON output of the step of each name for
	// running it, so a test doesn't need to fake the service the step
	// calls. Make each with with_step. A replaced step is recorded as
	// completed with 0 tries, which assert_step_tries(name, 0) checks.
	steps map[string]string
	// tokens are the tokens the run owns from its start, as
	// workflow.claim_token makes it, so the test can resume a token
	// before the run reaches its wait. Make each with claim_token.
	tokens []string
}

// with_step returns the JSON of output, for RunOptions.steps:
//
//	mut run := workflowtest.start(client, Checkout{order_id: 1}, steps: {
//		'charge card': workflowtest.with_step(Receipt{id: 're_1'})
//	})
pub fn with_step[T](output T) string {
	return json2.encode(output)
}

// claim_token returns the name of token, for RunOptions.tokens.
pub fn claim_token[T](token workflow.Token[T]) string {
	return token.name
}

// Run is a workflow run driven inside a test, which start makes. Its
// assertions inspect the run as the latest advance or resume left it, and
// return the run for chaining.
@[heap]
pub struct Run {
	client       Contexts
	replacements map[string]string
pub:
	id workflow.RunID
mut:
	info  workflow.RunInfo
	found bool
}

// start saves a new run of w on the application that client tests, and
// advances it until it completes, fails or suspends, as a worker would.
// It panics when saving or advancing the run fails.
pub fn start[W](client Contexts, w W, opts RunOptions) &Run {
	ctx := client.context()
	mut workflows := workflow.workflows_of(ctx) or {
		panic('workflowtest: start needs a test client of an application')
	}
	id := workflows.save[W](ctx, w, opts.tokens) or {
		panic("workflowtest: the run couldn't be saved: ${err.msg()}")
	}
	mut r := &Run{
		client:       client
		replacements: opts.steps.clone()
		id:           id
	}
	return r.advance()
}

// info returns the run as the latest advance left it.
pub fn (r &Run) info() workflow.RunInfo {
	return r.info
}

// advance runs the next turn of the run, such as after moving the clock
// past a sleep with client.travel. It panics when advancing or reading
// the run fails.
pub fn (mut r Run) advance() &Run {
	ctx := r.client.context()
	mut w := workflow.from(ctx)
	w.advance(ctx, r.id, r.replacements) or {
		panic("workflowtest: the run couldn't advance: ${err.msg()}")
	}
	info, found := workflow.find(ctx, r.id) or {
		panic("workflowtest: the run couldn't be read: ${err.msg()}")
	}
	r.info = info
	r.found = found
	return r
}

// resume delivers value to the token, as workflow.resume does, and
// advances the run. For a workflow reading from an inbox, resume once per
// message, in order. It panics when the run doesn't own the token, or
// resuming or advancing fails. A run owns a token once it reaches a wait
// for it, or from its start with RunOptions.tokens.
pub fn resume[T](mut r Run, token workflow.Token[T], value T) &Run {
	ctx := r.client.context()
	mut store := workflow.from(ctx).store()
	resumed := store.resume(ctx, token.name, json2.encode(value)) or {
		panic('workflowtest: the token "${token.name}" couldn\'t be resumed: ${err.msg()}')
	}
	if resumed.owner == '' {
		panic('workflowtest: the run ${r.id} doesn\'t own the token "${token.name}": it hasn\'t reached a wait for the token, so claim the token at the start with RunOptions.tokens')
	}
	if resumed.owner != r.id {
		panic('workflowtest: the token "${token.name}" is owned by the run ${resumed.owner}, not the run ${r.id}')
	}
	return r.advance()
}

fn (r &Run) read() workflow.RunInfo {
	if !r.found {
		panic('workflowtest: the run ${r.id} is gone from its store')
	}
	return r.info
}

// str shows the run's status, error and steps, as assertion failures do.
pub fn (r &Run) str() string {
	info := r.info
	if !r.found {
		return 'run ${r.id} is gone from its store'
	}
	mut b := 'run ${info.id} of ${info.workflow} is ${info.status}'
	if info.error != '' {
		b += ': ${info.error}'
	}
	for step in info.steps {
		b += '\n  ${step.kind} "${step.name}" ${step.status}'
		if step.kind == .step {
			b += ' after ${step.tries} tries'
		}
		if step.error != '' {
			b += ': ${step.error}'
		}
	}
	return b
}

// is reports whether the run has status, and panics with what the run
// didn't do when it hasn't.
fn (r &Run) is(status workflow.Status, didnt string) {
	if r.read().status != status {
		panic('workflowtest: the run ${didnt}\n${r.str()}')
	}
}

// assert_completed fails unless the run completed.
pub fn (r &Run) assert_completed() &Run {
	r.is(.completed, "didn't complete")
	return r
}

// assert_completed_with fails unless the run completed with expected as
// its output, both compared as canonical JSON.
pub fn (r &Run) assert_completed_with[T](expected T) &Run {
	r.is(.completed, "didn't complete")
	want := canonical(json2.encode(expected))
	got := canonical(r.info.output)
	if got != want {
		panic('workflowtest: the run returned ${got}, want ${want}')
	}
	return r
}

// canonical returns text with sorted object keys, so equal documents
// compare equal, or text itself when it isn't JSON.
fn canonical(text string) string {
	value := json2.decode[json2.Any](text) or { return text }
	return canonical_value(value)
}

fn canonical_value(v json2.Any) string {
	match v {
		map[string]json2.Any {
			mut keys := v.keys()
			keys.sort()
			return '{' + keys.map(json2.encode(it) + ':' + canonical_value(v[it] or { json2.Any('') })).join(',') +
				'}'
		}
		[]json2.Any {
			return '[' + v.map(canonical_value(it)).join(',') + ']'
		}
		else {
			return json2.encode(v)
		}
	}
}

// assert_failed fails unless the run failed.
pub fn (r &Run) assert_failed() &Run {
	r.is(.failed, "didn't fail")
	return r
}

// assert_failed_with fails unless the run failed with an error that
// contains message.
pub fn (r &Run) assert_failed_with(message string) &Run {
	r.is(.failed, "didn't fail")
	if !r.info.error.contains(message) {
		panic('workflowtest: the run failed with "${r.info.error}", which doesn\'t contain "${message}"')
	}
	return r
}

// assert_cancelled fails unless the run was cancelled.
pub fn (r &Run) assert_cancelled() &Run {
	r.is(.cancelled, "wasn't cancelled")
	return r
}

// assert_sleeping fails unless the run waits on a sleep.
pub fn (r &Run) assert_sleeping() &Run {
	info := r.read()
	sleeping := info.status == .waiting && info.steps.any(it.kind == .sleep && it.status == .pending)
	if !sleeping {
		panic("workflowtest: the run isn't sleeping\n${r.str()}")
	}
	return r
}

// assert_waiting_for fails unless the run waits for the token called
// token, with a wait or an inbox.
pub fn (r &Run) assert_waiting_for(token string) &Run {
	info := r.read()
	if info.status != .waiting || token !in info.waiting_for() {
		panic('workflowtest: the run isn\'t waiting for "${token}"\n${r.str()}')
	}
	return r
}

// assert_retrying fails unless the step called name failed and waits to
// be tried again.
pub fn (r &Run) assert_retrying(name string) &Run {
	info := r.read()
	step := info.step(.step, name) or { workflow.StepInfo{} }
	if info.status != .waiting || step.name != name || step.status != .pending {
		panic('workflowtest: the step "${name}" isn\'t waiting to be tried again\n${r.str()}')
	}
	return r
}

// assert_step_ran fails unless the step called name completed.
pub fn (r &Run) assert_step_ran(name string) &Run {
	step := r.read().step(.step, name) or {
		panic('workflowtest: the step "${name}" didn\'t complete\n${r.str()}')
	}
	if step.status != .completed {
		panic('workflowtest: the step "${name}" didn\'t complete\n${r.str()}')
	}
	return r
}

// assert_step_not_ran fails when the run ever reached the step called
// name.
pub fn (r &Run) assert_step_not_ran(name string) &Run {
	if _ := r.read().step(.step, name) {
		panic('workflowtest: the step "${name}" was tried\n${r.str()}')
	}
	return r
}

// assert_step_tries fails unless the step called name was tried exactly
// tries times. A step replaced through RunOptions.steps has 0 tries.
pub fn (r &Run) assert_step_tries(name string, tries int) &Run {
	step := r.read().step(.step, name) or {
		panic('workflowtest: the step "${name}" wasn\'t tried\n${r.str()}')
	}
	if step.tries != tries {
		panic('workflowtest: the step "${name}" was tried ${step.tries} times, want ${tries}\n${r.str()}')
	}
	return r
}
