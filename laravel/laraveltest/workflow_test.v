// Durable workflows in an application, as the Go port's workflows_test.go
// checks them: replays, retries and their backoff, compensation, replaced
// steps, waits and their timeouts, token ownership, inboxes, parallel
// tasks, the replay rules, failed hooks and events, cancellation, unique
// starts, attributes and purging, delayed starts, resume and webhook URLs,
// the workflow:* commands, the fake, and the store contract.
module laraveltest

import context
import sync
import time
import x.json2
import laravel
import laravel.cache
import laravel.config
import laravel.db
import laravel.db.sqlite
import laravel.event
import laravel.eventtest
import laravel.feature
import laravel.log
import laravel.queue
import laravel.routing
import laravel.session
import laravel.tracing
import laravel.web
import laravel.workflow
import laravel.workflowtest

// Flow notes are what the test workflows write down, by key.
@[heap]
struct FlowNotes {
mut:
	mu &sync.Mutex = sync.new_mutex()
	m  map[string][]string
	n  int
}

const flow_notes = &FlowNotes{}

// flow_note writes down what happened under a key, and returns how many
// times it has.
fn flow_note(key string, what string) int {
	mut n := flow_notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	mut list := n.m[key] or { []string{} }
	list << what
	n.m[key] = list
	return list.filter(it == what).len
}

fn flow_noted(key string) []string {
	mut n := flow_notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	return (n.m[key] or { []string{} }).clone()
}

// flow_key returns a key for flow_note that no other test shares.
fn flow_key(name string) string {
	mut n := flow_notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	n.n++
	return '${name}#${n.n}'
}

// FlowLogs keeps what the application logs.
@[heap]
struct FlowLogs {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	text string
}

fn (mut l FlowLogs) write(buf []u8) !int {
	l.mu.lock()
	l.text += buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn (mut l FlowLogs) all() string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.text
}

fn workflow_client(definitions ...workflow.Definition) &Client {
	return new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		workflows: definitions
	})
}

// Receipt is what CheckoutFlow's charge step returns.
struct Receipt {
	id     string
	amount int
}

// CheckoutFlow charges, sleeps a day, and ships, noting every step it
// runs under key. Its charge fails fail_charge times first.
struct CheckoutFlow {
	key         string
	fail_charge int
	fatal       bool
}

fn (c CheckoutFlow) handle(mut run workflow.Run) !string {
	flow_note(c.key, 'handle')
	charged := workflow.step[Receipt](mut run, 'charge', fn [c] (_ context.Context) !Receipt {
		n := flow_note(c.key, 'charge')
		if n <= c.fail_charge {
			if c.fatal {
				return workflow.fatal(error('the card was declined'))
			}
			return error('the gateway timed out on try ${n}')
		}
		return Receipt{
			id:     're_1'
			amount: 4200
		}
	}, tries: 3, backoff: [time.minute, 5 * time.minute]) or {
		if err is workflow.StepFailedError {
			run.do('release stock', fn [c] (_ context.Context) ! {
				flow_note(c.key, 'release')
			})!
		}
		return err
	}
	run.sleep(24 * time.hour)!
	run.do('ship', fn [c] (_ context.Context) ! {
		flow_note(c.key, 'ship')
	})!
	return charged.id
}

fn checkout_flow() workflow.Definition {
	return workflow.define_with_output[CheckoutFlow, string]()
}

fn test_a_workflow_replays_its_journal_and_runs_each_step_once() {
	client := workflow_client(checkout_flow())
	key := flow_key(@FN)

	mut run := workflowtest.start(client, CheckoutFlow{ key: key })
	run.assert_sleeping().assert_step_ran('charge').assert_step_not_ran('ship')

	run.advance().assert_sleeping()
	client.travel(24 * time.hour + time.second)
	run.advance().assert_completed_with('re_1').assert_step_ran('ship').assert_step_tries('charge',
		1)

	assert flow_noted(key).join(',') == 'handle,charge,handle,handle,ship'
}

fn test_a_failed_step_waits_for_its_backoff_before_its_next_try() {
	client := workflow_client(checkout_flow())
	key := flow_key(@FN)

	mut run := workflowtest.start(client, CheckoutFlow{ key: key, fail_charge: 2 })
	run.assert_retrying('charge')

	run.advance().assert_retrying('charge').assert_step_tries('charge', 1)
	client.travel(time.minute + time.second)
	run.advance().assert_retrying('charge').assert_step_tries('charge', 2)
	client.travel(time.minute + time.second)
	run.advance().assert_retrying('charge').assert_step_tries('charge', 2)
	client.travel(4 * time.minute)
	run.advance().assert_sleeping().assert_step_tries('charge', 3)
}

fn test_a_step_that_runs_out_of_tries_fails_so_the_workflow_can_compensate() {
	client := workflow_client(checkout_flow())
	key := flow_key(@FN)

	run := workflowtest.start(client, CheckoutFlow{ key: key, fail_charge: 1, fatal: true })
	run.assert_failed_with('the card was declined').assert_step_ran('release stock').assert_step_tries('charge',
		1)

	step := run.info().step(.step, 'charge') or { panic('the charge step is missing') }
	assert step.status == .failed
	assert step.error == 'the card was declined'
}

fn test_a_replaced_step_returns_its_replacement() {
	client := workflow_client(checkout_flow())
	key := flow_key(@FN)

	mut run := workflowtest.start(client, CheckoutFlow{ key: key }, steps: {
		'charge': workflowtest.with_step(Receipt{ id: 're_test' })
	})
	client.travel(25 * time.hour)
	run.advance().assert_completed_with('re_test').assert_step_tries('charge', 0)

	got := flow_noted(key)
	assert got.len > 0
	assert 'charge' !in got
}

// decision_token is the token of an approver's decision on an expense.
fn decision_token(expense int) workflow.Token[string] {
	return workflow.token[string]('expenses.${expense}.decision')
}

// ApprovalFlow waits up to three days for a decision on its expense, then
// notes it.
struct ApprovalFlow {
	key     string
	expense int
}

fn (a ApprovalFlow) handle(mut run workflow.Run) !string {
	run.set_attribute('expense', a.expense.str())
	run.do('notify approver', fn [a] (_ context.Context) ! {
		flow_note(a.key, 'notify')
	})!
	decided := workflow.wait_within(mut run, decision_token(a.expense), 72 * time.hour)!
	if !decided.ok {
		return 'expired'
	}
	return decided.value
}

fn approval_flow() workflow.Definition {
	return workflow.define_with_output[ApprovalFlow, string]()
}

fn test_a_resumed_wait_returns_its_value() {
	client := workflow_client(approval_flow())
	ctx := client.context()

	id := workflow.start(ctx, ApprovalFlow{ key: flow_key(@FN), expense: 7 }) or { panic(err) }
	mut info, _ := workflow.find(ctx, id) or { panic(err) }
	assert info.status == .waiting
	assert info.attributes['expense'] or { '' } == '7'
	waiting, found := workflow.waiting_for(ctx, decision_token(7).name) or { panic(err) }
	assert found
	assert waiting.id == id

	resumed := workflow.resume(ctx, decision_token(7), 'approved') or { panic(err) }
	assert resumed == .delivered
	info, _ = workflow.find(ctx, id) or { panic(err) }
	assert info.status == .completed
	assert info.output == '"approved"'

	again := workflow.resume(ctx, decision_token(7), 'rejected') or { panic(err) }
	assert again == .not_found
	_, still := workflow.waiting_for(ctx, decision_token(7).name) or { panic(err) }
	assert !still, 'a run waits for the token of a finished run'
	workflowtest.start(client, ApprovalFlow{ key: flow_key(@FN), expense: 7 }).assert_waiting_for(decision_token(7).name)
}

fn test_one_unfinished_run_owns_a_token() {
	client := workflow_client(approval_flow())
	ctx := client.context()

	mut owner := workflowtest.start(client, ApprovalFlow{ key: flow_key(@FN), expense: 10 })
	owner.assert_waiting_for(decision_token(10).name)
	workflowtest.start(client, ApprovalFlow{ key: flow_key(@FN), expense: 10 }).assert_failed_with('waits for the token `expenses.10.decision`, which the unfinished run ${owner.id} owns')
	workflow.claim_token(decision_token(10).name).start(ctx, ApprovalFlow{
		key:     flow_key(@FN)
		expense: 10
	}) or {
		if err is workflow.TokenOwnedError {
			assert err.owner == owner.id
		} else {
			assert false, 'a start that claims an owned token returned ${err}'
		}
		workflowtest.resume(mut owner, decision_token(10), 'approved').assert_completed_with('approved')
		return
	}
	assert false, 'a start that claims an owned token started'
}

fn test_a_wait_times_out_after_its_timeout() {
	client := workflow_client(approval_flow())

	mut run := workflowtest.start(client, ApprovalFlow{ key: flow_key(@FN), expense: 8 })
	run.assert_waiting_for(decision_token(8).name)
	client.travel(71 * time.hour)
	run.advance().assert_waiting_for(decision_token(8).name)
	client.travel(2 * time.hour)
	run.advance().assert_completed_with('expired')

	step := run.info().step(.wait, decision_token(8).name) or { panic('the wait is missing') }
	assert step.timed_out, "the wait didn't record its timeout: ${step}"
}

fn test_a_resume_before_the_wait_is_kept_only_for_a_run_that_claimed_the_token() {
	client := workflow_client(approval_flow())
	ctx := client.context()

	lost := workflow.resume(ctx, decision_token(9), 'approved') or { panic(err) }
	assert lost == .not_found
	id := workflow.claim_token(decision_token(9).name).delay(time.hour).start(ctx, ApprovalFlow{
		key:     flow_key(@FN)
		expense: 9
	}) or { panic(err) }
	kept := workflow.resume(ctx, decision_token(9), 'rejected') or { panic(err) }
	assert kept == .delivered
	client.travel(time.hour + time.second)
	client.command('workflow:recover').assert_successful()
	info, _ := workflow.find(ctx, id) or { panic(err) }
	assert info.status == .completed
	assert info.output == '"rejected"'
}

// votes is the token of the votes on an expense.
fn votes(expense int) workflow.Token[int] {
	return workflow.token[int]('expenses.${expense}.votes')
}

// BallotFlow counts votes from its inbox until three arrive or a day
// passes without one.
struct BallotFlow {
	expense int
}

fn (b BallotFlow) handle(mut run workflow.Run) !int {
	mut inbox := workflow.inbox(mut run, votes(b.expense))
	mut total := 0
	for _ in 0 .. 3 {
		vote := inbox.next_within(24 * time.hour)!
		if !vote.ok {
			return total
		}
		total += vote.value
	}
	return total
}

fn test_an_inbox_reads_every_value_in_order() {
	client := workflow_client(workflow.define_with_output[BallotFlow, int]())
	ctx := client.context()

	mut run := workflowtest.start(client, BallotFlow{ expense: 1 }, tokens: [
		workflowtest.claim_token(votes(1)),
	])
	run.assert_waiting_for(votes(1).name)
	workflow.resume(ctx, votes(1), 1) or { panic(err) }
	workflow.resume(ctx, votes(1), 10) or { panic(err) }
	run.advance().assert_waiting_for(votes(1).name)
	workflowtest.resume(mut run, votes(1), 100).assert_completed_with(111)

	mut timed_out := workflowtest.start(client, BallotFlow{ expense: 2 })
	workflowtest.resume(mut timed_out, votes(2), 5)
	client.travel(25 * time.hour)
	timed_out.advance().assert_completed_with(5)
}

// TallyFlow waits for a decision on its expense, then for one vote.
struct TallyFlow {
	expense int
}

fn (f TallyFlow) handle(mut run workflow.Run) !string {
	d := workflow.wait_for(mut run, decision_token(f.expense))!
	mut inbox := workflow.inbox(mut run, votes(f.expense))
	vote := inbox.next()!
	return '${d} by ${vote}'
}

fn test_a_wait_and_an_inbox_read_without_a_timeout_return_their_values() {
	client := workflow_client(workflow.define_with_output[TallyFlow, string]())
	ctx := client.context()

	mut run := workflowtest.start(client, TallyFlow{ expense: 3 })
	run.assert_waiting_for(decision_token(3).name)
	client.travel(365 * 24 * time.hour)
	run.advance().assert_waiting_for(decision_token(3).name)
	workflowtest.resume(mut run, decision_token(3), 'approved').assert_waiting_for(votes(3).name)
	workflowtest.resume(mut run, votes(3), 2).assert_completed_with('approved by 2')

	mut undecodable := workflowtest.start(client, TallyFlow{ expense: 4 })
	workflow.resume(ctx, workflow.token[int](decision_token(4).name), 5) or { panic(err) }
	undecodable.advance().assert_failed_with('the value resumed for the token `expenses.4.decision`')
}

// Started is a gate that two parallel steps share: the second closes it.
@[heap]
struct Started {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	closed bool
	ch     chan bool = chan bool{cap: 1}
}

fn (mut s Started) close() {
	s.mu.lock()
	if !s.closed {
		s.closed = true
		s.ch.close()
	}
	s.mu.unlock()
}

// FanOutFlow runs two steps at the same time, and fails the second
// fail_second times first.
struct FanOutFlow {
	key         string
	fail_second int
}

fn (f FanOutFlow) handle(mut run workflow.Run) !int {
	mut started := &Started{}
	mut first := workflow.task[int](mut run, 'first', fn [f, mut started] (_ context.Context) !int {
		flow_note(f.key, 'first')
		select {
			_ := <-started.ch {}
			5 * time.second {
				return error("the second step didn't run at the same time")
			}
		}
		return 1
	})
	mut second := workflow.task[int](mut run, 'second', fn [f, mut started] (_ context.Context) !int {
		if flow_note(f.key, 'second') <= f.fail_second {
			started.close()
			return error('not yet')
		}
		started.close()
		return 2
	}, backoff: [time.minute])
	a := first.wait()!
	b := second.wait()!
	return a + b
}

fn test_parallel_steps_run_at_the_same_time_and_keep_their_results_across_a_retry() {
	client := workflow_client(workflow.define_with_output[FanOutFlow, int]())
	key := flow_key(@FN)

	workflowtest.start(client, FanOutFlow{ key: key + 'ok' }).assert_completed_with(3)

	mut run := workflowtest.start(client, FanOutFlow{ key: key, fail_second: 1 })
	run.assert_retrying('second').assert_step_ran('first')
	client.travel(2 * time.minute)
	run.advance().assert_completed_with(3).assert_step_tries('first', 1).assert_step_tries('second',
		2)

	got := flow_noted(key).join(',')
	assert got in ['first,second,second', 'second,first,second'], 'the steps ran as ${got}'
}

// BrokenFlow breaks a rule the runtime checks.
struct BrokenFlow {
	rule string
}

fn (b BrokenFlow) handle(mut run workflow.Run) ! {
	match b.rule {
		'twice' {
			for _ in 0 .. 2 {
				run.do('send', fn (_ context.Context) ! {})!
			}
		}
		'unnamed sleep' {
			mut t := workflow.task[int](mut run, 'work', fn (_ context.Context) !int {
				return 1
			})
			run.sleep(time.hour)!
			t.wait()!
		}
		else {}
	}
}

fn test_a_workflow_that_breaks_a_replay_rule_fails() {
	client := workflow_client(workflow.define[BrokenFlow]())

	workflowtest.start(client, BrokenFlow{ rule: 'twice' }).assert_failed_with('the step `send` runs twice')
	workflowtest.start(client, BrokenFlow{ rule: 'unnamed sleep' }).assert_failed_with('sleeps without a name while a task is outstanding')
}

// SignupFlow fails when fail is set, and notes its failed method's error.
struct SignupFlow {
	key  string
	fail bool
}

fn (s SignupFlow) workflow_name() string {
	return 'signup'
}

fn (s SignupFlow) handle(mut run workflow.Run) ! {
	if s.fail {
		return AccountError{}
	}
	run.sleep(time.hour, name: 'grace period')!
}

fn (s SignupFlow) failed(_ context.Context, err IError) ! {
	flow_note(s.key, 'failed: ' + err.msg())
}

// AccountError is SignupFlow's failure.
struct AccountError {
	Error
}

fn (e AccountError) msg() string {
	return "the account couldn't be created"
}

fn signup_flow() workflow.Definition {
	return workflow.define[SignupFlow]()
}

fn test_a_failed_run_calls_failed_reports_and_dispatches_run_failed() {
	mut logs := &FlowLogs{}
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		logger:    log.new(log.new_context_handler(log.new_text_handler(logs)))
		workflows: [signup_flow()]
	})
	dispatched := eventtest.new(client.context())
	key := flow_key(@FN)

	workflowtest.start(client, SignupFlow{ key: key, fail: true }).assert_failed_with("the account couldn't be created")

	assert flow_noted(key).join(',') == "failed: the account couldn't be created"
	dispatched.assert_dispatched_matching[workflow.RunFailed](fn (e workflow.RunFailed) bool {
		return e.workflow == 'signup' && e.error == "the account couldn't be created"
	})
	assert logs.all().contains('level=ERROR msg="the account couldn\'t be created" type=AccountError'), 'the failure went unreported:\n${logs.all()}'
}

fn test_a_completed_run_dispatches_run_completed() {
	client := workflow_client(signup_flow())
	dispatched := eventtest.new(client.context())

	mut run := workflowtest.start(client, SignupFlow{})
	run.assert_sleeping()
	step := run.info().step(.sleep, 'grace period') or { panic('the named sleep is missing') }
	assert step.status == .pending
	dispatched.assert_nothing_dispatched()
	client.travel(time.hour)
	run.advance().assert_completed()
	id := run.id
	dispatched.assert_dispatched_matching[workflow.RunCompleted](fn [id] (e workflow.RunCompleted) bool {
		return e.run_id == id && e.workflow == 'signup'
	})
}

fn test_cancelling_a_run_stops_it_and_dispatches_run_cancelled() {
	client := workflow_client(signup_flow())
	dispatched := eventtest.new(client.context())
	ctx := client.context()

	mut run := workflowtest.start(client, SignupFlow{})
	run.assert_sleeping()
	cancelled := workflow.cancel(ctx, run.id, 'the customer left') or { panic(err) }
	assert cancelled
	client.travel(2 * time.hour)
	run.advance().assert_cancelled()
	assert run.info().error == 'the customer left'
	id := run.id
	dispatched.assert_dispatched_matching[workflow.RunCancelled](fn [id] (e workflow.RunCancelled) bool {
		return e.run_id == id && e.reason == 'the customer left'
	})
	dispatched.assert_not_dispatched[workflow.RunCompleted]()

	again := workflow.cancel(ctx, run.id, '') or { panic(err) }
	assert !again
}

fn test_start_once_starts_one_run_per_key_until_it_ends() {
	client := workflow_client(signup_flow())
	ctx := client.context()

	first := workflow.start_once(ctx, 'users.1', SignupFlow{}) or { panic(err) }
	assert first.outcome == .new
	second := workflow.start_once(ctx, 'users.1', SignupFlow{}) or { panic(err) }
	assert second.outcome == .existing
	assert second.id == first.id
	assert json2.encode(second) == '{"id":"${first.id}","outcome":"existing"}'
	other := workflow.start_once(ctx, 'users.2', SignupFlow{}) or { panic(err) }
	assert other.outcome == .new
	assert other.id != first.id

	workflow.cancel(ctx, first.id, '') or { panic(err) }
	third := workflow.start_once(ctx, 'users.1', SignupFlow{}) or { panic(err) }
	assert third.outcome == .new
	assert third.id != first.id
}

fn test_start_attributes_select_runs_and_purge_deletes_their_data() {
	client := workflow_client(signup_flow())
	ctx := client.context()

	kept := workflow.attribute('team', '7').start(ctx, SignupFlow{ key: 'kept' }) or { panic(err) }
	purged := workflow.attribute('team', '8').purge_when_finished().start(ctx, SignupFlow{
		key:  'secret'
		fail: true
	}) or { panic(err) }

	mut store := workflow.from(ctx).store()
	runs := store.list(ctx, workflow.Filter{
		attributes: {
			'team': '7'
		}
	}) or { panic(err) }
	assert runs.len == 1
	assert runs[0].id == kept
	failed := store.list(ctx, workflow.Filter{ status: .failed, workflow: 'signup' }) or {
		panic(err)
	}
	assert failed.len == 1
	assert failed[0].id == purged

	info, _ := workflow.find(ctx, purged) or { panic(err) }
	record := (store.find(ctx, purged) or { panic(err) }).run
	assert info.purged
	assert !record.input.contains('secret'), 'the purged run kept its input: ${record}'
	assert !record.context.contains('secret')
	assert info.attributes['team'] or { '' } == '8'
}

fn test_a_delayed_start_waits_for_recover() {
	client := workflow_client(signup_flow())
	ctx := client.context()

	id := workflow.delay(time.hour).start(ctx, SignupFlow{ fail: true }) or { panic(err) }
	mut info, _ := workflow.find(ctx, id) or { panic(err) }
	assert info.status == .pending
	trial_ends := client.now().add(48 * time.hour)
	later := workflow.delay_until(trial_ends).start(ctx, SignupFlow{}) or { panic(err) }
	later_info, _ := workflow.find(ctx, later) or { panic(err) }
	assert later_info.wake_at == trial_ends, 'the run delayed until ${trial_ends} wakes at ${later_info.wake_at}'
	client.command('workflow:recover').assert_successful().assert_error_output_contains('No overdue workflow runs found.')

	client.travel(time.hour + time.second)
	client.command('workflow:recover').assert_successful().assert_error_output_contains('1 workflow run woken.')
	info, _ = workflow.find(ctx, id) or { panic(err) }
	assert info.status == .failed
}

fn test_a_resume_url_resumes_its_run_once() {
	client := workflow_client(approval_flow())
	ctx := client.context()

	id := workflow.start(ctx, ApprovalFlow{ key: flow_key(@FN), expense: 11 }) or { panic(err) }
	path := workflow.resume_url(ctx, decision_token(11), 'approved', expires: time.hour) or {
		panic(err)
	}

	client.head(path).assert_status(405)
	client.get(path.replace_once('approved', 'rejected')).assert_status(403)
	mut info, _ := workflow.find(ctx, id) or { panic(err) }
	assert info.status == .waiting, 'a rejected request resumed the run'

	client.get(path).assert_status(202)
	info, _ = workflow.find(ctx, id) or { panic(err) }
	assert info.status == .completed
	assert info.output == '"approved"'
	client.get(path).assert_status(404)

	client.travel(2 * time.hour)
	client.get(path).assert_status(403)
}

fn test_a_webhook_url_resumes_its_run_with_the_body() {
	client := workflow_client(approval_flow())
	ctx := client.context()

	id := workflow.start(ctx, ApprovalFlow{ key: flow_key(@FN), expense: 12 }) or { panic(err) }
	path := workflow.webhook_url(ctx, decision_token(12)) or { panic(err) }

	client.request('POST', path, body: '{not json').assert_status(400)
	client.post_json(path, 'rejected').assert_status(202)
	info, _ := workflow.find(ctx, id) or { panic(err) }
	assert info.status == .completed
	assert info.output == '"rejected"'
}

fn test_a_resume_url_through_a_route_of_your_own_answers_with_its_handler() {
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		workflows: [approval_flow()]
		routes:    laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/expenses/{expense}/decided', fn (mut r web.Request) web.Response {
					resumed := workflow.accept[string](mut r) or { return web.fail(err) }
					if resumed.outcome == .not_found {
						return web.text('already decided')
					}
					return web.text('expense ${r.path_value('expense')} ${resumed.value}')
				}).name('expenses.decided')
			}
		}
	})
	ctx := client.context()

	workflow.start(ctx, ApprovalFlow{ key: flow_key(@FN), expense: 13 }) or { panic(err) }
	path := workflow.resume_url(ctx, decision_token(13), 'approved',
		through: 'expenses.decided'
		params:  {
			'expense': '13'
		}
	) or { panic(err) }
	assert path.contains('/expenses/13/decided?'), 'the URL is ${path}'

	client.get(path).assert_ok().assert_see('expense 13 approved')
	client.get(path).assert_ok().assert_see('already decided')
}

fn test_the_workflow_commands_list_show_cancel_retry_and_prune_runs() {
	client := workflow_client(signup_flow(), approval_flow())
	ctx := client.context()

	sleeping := workflow.attribute('team', '7').start(ctx, SignupFlow{}) or { panic(err) }
	failed := workflow.start(ctx, SignupFlow{ fail: true }) or { panic(err) }
	waiting := workflow.start(ctx, ApprovalFlow{ key: flow_key(@FN), expense: 20 }) or {
		panic(err)
	}

	client.command('workflow:list').assert_successful().assert_output_contains(sleeping).assert_output_contains(failed).assert_output_contains(waiting)
	client.command('workflow:list --status=failed --json').assert_successful().assert_output_contains('"id":"${failed}"').assert_output_missing(sleeping)
	client.command('workflow:list --attribute=team=7').assert_successful().assert_output_contains(sleeping).assert_output_missing(failed)
	client.command('workflow:list --status=sleeping').assert_failed()
	client.command('workflow:list --name=nothing').assert_successful().assert_error_output_contains('No workflow runs found.')

	client.command('workflow:show ${sleeping}').assert_successful().assert_output_contains('Status    waiting').assert_output_contains('Attribute team=7').assert_output_contains('grace period')
	client.command('workflow:show ${failed}').assert_successful().assert_output_contains("Error     the account couldn't be created")
	client.command('workflow:show ${waiting} --json').assert_successful().assert_output_contains('"kind":"wait"')
	client.command('workflow:show 0190a0a0-0000-7000-8000-000000000000').assert_failed().assert_error_output_contains('no workflow run has the ID')

	client.command('workflow:cancel --status=waiting').assert_failed()
	client.command('workflow:cancel 1 --status=waiting').assert_failed().assert_error_output_contains('give either the IDs of the runs to cancel or filters, not both')
	client.command('workflow:cancel').assert_failed().assert_error_output_contains('give the IDs of the runs to cancel, or select them with `--status`, `--name`, or `--attribute`')
	client.command('workflow:cancel --status=completed').assert_failed().assert_error_output_contains("a run that has completed, failed, or been cancelled can't be cancelled")
	client.command('workflow:cancel --name=signup --force --reason=closed').assert_successful().assert_error_output_contains('Workflow run `${sleeping}` cancelled.').assert_output_missing(failed)
	client.command('workflow:show ${sleeping}').assert_output_contains('Reason    closed')
	client.command('workflow:cancel ${sleeping}').assert_failed().assert_error_output_contains('has already ended')
	client.command('workflow:cancel ${waiting}').assert_successful()

	client.command('workflow:retry ${sleeping}').assert_failed().assert_error_output_contains("hasn't failed")
	client.command('workflow:retry ${failed}').assert_successful().assert_error_output_contains('retried.')
	info, _ := workflow.find(ctx, failed) or { panic(err) }
	assert info.status == .failed, 'the retried run is ${info.status}, want failed again'

	client.command('workflow:prune').assert_successful().assert_error_output_contains('No finished workflow runs found.')
	client.travel(25 * time.hour)
	client.command('workflow:prune').assert_successful().assert_error_output_contains('3 workflow runs deleted.')
	client.command('workflow:list').assert_successful().assert_error_output_contains('No workflow runs found.')
}

fn test_the_fake_records_starts_in_place_of_running_them() {
	client := workflow_client(signup_flow(), approval_flow())
	ctx := client.context()
	started := workflowtest.new(ctx, only: [workflowtest.name_of[SignupFlow]()])

	workflow.on_queue('onboarding').start(ctx, SignupFlow{ key: 'a' }) or { panic(err) }
	workflow.start(ctx, ApprovalFlow{ key: flow_key(@FN), expense: 30 }) or { panic(err) }

	started.assert_started_matching[SignupFlow](fn (w SignupFlow) bool {
		return w.key == 'a'
	})
	started.assert_started_times[SignupFlow](1)
	started.assert_not_started[ApprovalFlow]()
	starts := started.starts()
	assert starts.len == 1
	assert starts[0].queue == 'onboarding'
	assert starts[0].name == 'signup'
	_, found := workflow.waiting_for(ctx, decision_token(30).name) or { panic(err) }
	assert found, "the run the fake doesn't record didn't start"
}

fn test_the_memory_store_keeps_the_store_contract() {
	mut store := workflow.new_memory_store()
	workflowtest.store_contract(context.background(), mut store)
}

// SlowFlow runs a step that outlives its timeout, and notes the try it
// ran as.
struct SlowFlow {
	key string
}

fn (s SlowFlow) handle(mut run workflow.Run) ! {
	id := run.id()
	run.do('call the slow API', fn [s, id] (ctx context.Context) ! {
		attempt := workflow.current_step(ctx)
		flow_note(s.key, '${attempt.key[id.len + 1..]} try ${attempt.number}')
		mut c := ctx
		_ := <-c.done()
		return c.err()
	}, tries: 1, timeout: 20 * time.millisecond)!
}

fn test_a_step_fails_when_it_outlives_its_timeout() {
	client := workflow_client(workflow.define[SlowFlow]())

	key := flow_key(@FN)
	workflowtest.start(client, SlowFlow{ key: key }).assert_failed_with('the step ran longer than its timeout of 20ms')
	assert flow_noted(key).join(',') == 'call the slow API try 1'
}

// FlowSpans is a tracer that carries a trace across the queue, as an
// OpenTelemetry tracer does, and records each span with its parent.
@[heap]
struct FlowSpans {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	spans []&FlowSpan
}

@[heap]
struct FlowSpan {
	id     string
	parent string
	name   string
mut:
	attrs  map[string]string
	failed string
}

fn (mut s FlowSpan) set(attr tracing.Attr) {
	s.attrs[attr.key] = attr.value
}

fn (mut s FlowSpan) end(failed ?IError) {
	if e := failed {
		s.failed = e.msg()
	}
}

const flow_span_key = 'laraveltest.workflow.span'

fn (mut t FlowSpans) start(ctx context.Context, name string, _ tracing.Kind, _ time.Time, attrs []tracing.Attr) (context.Context, tracing.Span) {
	parent := ctx.value(flow_span_key) or { context.Any('') }
	t.mu.lock()
	mut span := &FlowSpan{
		id:     'span-${t.spans.len + 1}'
		parent: if parent is string { parent } else { '' }
		name:   name
	}
	for attr in attrs {
		span.attrs[attr.key] = attr.value
	}
	t.spans << span
	t.mu.unlock()
	return context.with_value(ctx, flow_span_key, context.Any(span.id)), span
}

fn (t &FlowSpans) inject(ctx context.Context) map[string]string {
	id := ctx.value(flow_span_key) or { return map[string]string{} }
	if id is string {
		return {
			'traceparent': '00-trace-${id}-01'
		}
	}
	return map[string]string{}
}

fn (t &FlowSpans) extract(ctx context.Context, carrier map[string]string) context.Context {
	if _ := ctx.value(flow_span_key) {
		return ctx
	}
	parts := carrier['traceparent'] or { return ctx }.split('-')
	if parts.len != 5 {
		return ctx
	}
	return context.with_value(ctx, flow_span_key, context.Any('${parts[2]}-${parts[3]}'))
}

fn (mut t FlowSpans) named(name string) []&FlowSpan {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	return t.spans.filter(it.name == name)
}

// root returns the span that span's trace starts with.
fn (mut t FlowSpans) root(span &FlowSpan) string {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	mut id := span.id
	mut parent := span.parent
	for parent != '' {
		id = parent
		parent = ''
		for s in t.spans {
			if s.id == id {
				parent = s.parent
			}
		}
	}
	return id
}

fn test_starting_and_resuming_a_run_continue_the_callers_trace() {
	client := workflow_client(approval_flow())
	mut spans := &FlowSpans{}
	traced := tracing.with_tracer(client.context(), tracing.Tracer(spans))
	mut tracer := tracing.tracer_of(traced) or { panic('no tracer') }

	sctx, mut started := tracer.start(traced, 'POST /expenses', .server, time.now(), [])
	workflow.start(sctx, ApprovalFlow{ key: flow_key(@FN), expense: 9 }) or { panic(err) }
	started.end(none)
	actx, mut approved := tracer.start(traced, 'POST /expenses/approve', .server, time.now(),
		[])
	workflow.resume(actx, decision_token(9), 'approved') or { panic(err) }
	approved.end(none)

	advances := spans.named('workflow laraveltest.ApprovalFlow')
	assert advances.len == 2, 'got ${advances.len} advance spans, want one for the start and one for the resume'
	assert spans.root(advances[0]) == 'span-1', 'the first advance is in the trace of ${spans.root(advances[0])}, want the starting request'
	assert spans.root(advances[1]) == spans.named('POST /expenses/approve')[0].id
	assert advances[0].attrs['workflow.name'] == 'laraveltest.ApprovalFlow'
	step := spans.named('step notify approver')
	assert step.len == 1
	assert step[0].parent == advances[0].id
	assert step[0].attrs['workflow.attempt'] == '1'
	assert step[0].attrs['workflow.step'] == 'notify approver'
}

// LoggedFlow logs inside its step, which fails its first try.
struct LoggedFlow {
	key string
}

fn (f LoggedFlow) handle(mut run workflow.Run) !string {
	workflow.step[string](mut run, 'charge', fn [f] (ctx context.Context) !string {
		log.from(ctx).info(ctx, 'charging card', log.attr('amount', 4999))
		if flow_note(f.key, 'charge') == 1 {
			return error('gateway timeout')
		}
		return 'paid'
	}, tries: 2, backoff: [time.second])!
	return 'done'
}

// line returns the line of text that contains what.
fn line(text string, what string) string {
	for l in text.split_into_lines() {
		if l.contains(what) {
			return l
		}
	}
	return ''
}

fn test_workflow_steps_tag_log_lines_and_retry_warnings() {
	mut logs := &FlowLogs{}
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		logger:    log.new(log.new_context_handler(log.new_text_handler(logs)))
		workflows: [workflow.define_with_output[LoggedFlow, string]()]
	})

	id := workflow.start(client.context(), LoggedFlow{ key: flow_key(@FN) }) or { panic(err) }

	step := line(logs.all(), 'msg="charging card"')
	assert step != '', 'missing the step log line in:\n${logs.all()}'
	for want in ['level=INFO', 'amount=4999', 'workflow=laraveltest.LoggedFlow',
		'workflow_run=${id}', 'step=charge', 'attempt=1'] {
		assert step.contains(want), 'the step log line ${step} has no ${want}'
	}
	retry := line(logs.all(), 'msg="a workflow step failed and will be tried again"')
	assert retry != '', 'missing the retry warning in:\n${logs.all()}'
	for want in ['level=WARN', 'workflow=laraveltest.LoggedFlow', 'workflow_run=${id}',
		'step=charge', 'attempt=1', 'error="gateway timeout"'] {
		assert retry.contains(want), 'the retry warning ${retry} has no ${want}'
	}
	assert !retry.contains(' try='), 'the retry warning still has try: ${retry}'
}

// ImmediateTimeoutFlow waits for a decision, then reads a vote, each
// within its timeout.
struct ImmediateTimeoutFlow {
	expense         int
	timeout_seconds i64
}

fn (f ImmediateTimeoutFlow) handle(mut run workflow.Run) !string {
	timeout := time.Duration(f.timeout_seconds) * time.second
	decided := workflow.wait_within(mut run, decision_token(f.expense), timeout)!
	if decided.ok {
		return 'wait:' + decided.value
	}
	mut inbox := workflow.inbox(mut run, votes(f.expense))
	vote := inbox.next_within(timeout)!
	if vote.ok {
		return 'inbox:${vote.value}'
	}
	return 'timed out'
}

fn test_wait_within_and_next_within_time_out_immediately_when_the_duration_is_not_positive() {
	client := workflow_client(workflow.define_with_output[ImmediateTimeoutFlow, string]())

	run := workflowtest.start(client, ImmediateTimeoutFlow{ expense: 60, timeout_seconds: 0 })
	run.assert_completed_with('timed out')
	step := run.info().step(.wait, decision_token(60).name) or { panic('the wait is missing') }
	assert step.timed_out, "the zero-duration wait_within didn't record its timeout: ${step}"
	workflowtest.start(client, ImmediateTimeoutFlow{ expense: 61, timeout_seconds: -1 }).assert_completed_with('timed out')

	ctx := client.context()
	id := workflow.claim_token(decision_token(62).name).delay(time.hour).start(ctx, ImmediateTimeoutFlow{
		expense:         62
		timeout_seconds: 0
	}) or { panic(err) }
	workflow.resume(ctx, decision_token(62), 'approved') or { panic(err) }
	client.travel(time.hour + time.second)
	client.command('workflow:recover').assert_successful()
	info, _ := workflow.find(ctx, id) or { panic(err) }
	assert info.status == .completed
	assert info.output == '"wait:approved"'
}

// Gate is a channel that one task closes and another waits on.
@[heap]
struct Gate {
mut:
	ch chan bool = chan bool{cap: 1}
}

fn (mut g Gate) open() {
	g.ch.close()
}

fn (mut g Gate) wait() {
	_ := <-g.ch
}

// ParallelEarlyReturnFlow returns or panics while a parallel task waits to
// be tried again.
struct ParallelEarlyReturnFlow {
	panics bool
}

fn (f ParallelEarlyReturnFlow) handle(mut run workflow.Run) ! {
	if f.panics {
		mut started := &Gate{}
		workflow.task[int](mut run, 'slow', fn [mut started] (_ context.Context) !int {
			started.open()
			return error('temporary outage')
		}, tries: 3, backoff: [time.minute])
		started.wait()
		panic('boom')
	}

	mut first_ready := &Gate{}
	mut first := workflow.task[int](mut run, 'first', fn [mut first_ready] (_ context.Context) !int {
		first_ready.open()
		return workflow.fatal(error('declined'))
	})
	mut second := workflow.task[int](mut run, 'second', fn [mut first_ready] (_ context.Context) !int {
		first_ready.wait()
		return error('temporary outage')
	}, tries: 3, backoff: [time.minute])
	first.wait()!
	second.wait()!
}

fn test_handle_returning_or_panicking_is_not_overridden_by_a_suspended_parallel_task() {
	client := workflow_client(workflow.define[ParallelEarlyReturnFlow]())

	workflowtest.start(client, ParallelEarlyReturnFlow{}).assert_failed_with('declined')
	workflowtest.start(client, ParallelEarlyReturnFlow{ panics: true }).assert_failed_with('the workflow panicked: boom')
}

// Seen is what the RunCancelled listener saw.
@[heap]
struct Seen {
mut:
	tenant       string
	impersonator i64
}

fn test_cancelling_a_run_restores_its_context_values_for_listeners() {
	mut seen := &Seen{}
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		workflows: [approval_flow()]
		listeners: [
			laravel.Listener(event.listen[workflow.RunCancelled](fn [mut seen] (ctx context.Context, _ workflow.RunCancelled) ! {
				if tenant := log.value_of(ctx, 'tenant') {
					if tenant is string {
						seen.tenant = tenant
					}
				}
				seen.impersonator = log.hidden[i64](ctx, 'impersonator') or { 0 }
			})),
		]
	})

	start_ctx := log.with_hidden(log.with(client.context(), log.attr('tenant', 'acme')),
		'impersonator', i64(7))
	id := workflow.purge_when_finished().start(start_ctx, ApprovalFlow{
		key:     flow_key(@FN)
		expense: 70
	}) or { panic(err) }

	cancel_ctx := log.with(client.context(), log.attr('tenant', 'admin'))
	cancelled := workflow.cancel(cancel_ctx, id, 'closed') or { panic(err) }
	assert cancelled
	assert seen.tenant == 'acme', 'the RunCancelled listener saw the tenant ${seen.tenant}'
	assert seen.impersonator == 7
}

fn test_run_info_waiting_for_is_empty_once_a_run_ends() {
	client := workflow_client(approval_flow())
	ctx := client.context()

	id := workflow.start(ctx, ApprovalFlow{ key: flow_key(@FN), expense: 71 }) or { panic(err) }
	workflow.cancel(ctx, id, 'closed') or { panic(err) }
	info, found := workflow.find(ctx, id) or { panic(err) }
	assert found
	assert info.waiting_for().len == 0
}

// CancelDuringStepFlow cancels its own run inside its step.
struct CancelDuringStepFlow {
	key string
}

fn (f CancelDuringStepFlow) handle(mut run workflow.Run) ! {
	id := run.id()
	run.do('work', fn [id] (ctx context.Context) ! {
		workflow.cancel(ctx, id, 'closed')!
		return error('aborted mid-step')
	})!
}

fn test_a_cancelled_step_does_not_log_a_retry_warning() {
	mut logs := &FlowLogs{}
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		logger:    log.new(log.new_context_handler(log.new_text_handler(logs)))
		workflows: [workflow.define[CancelDuringStepFlow]()]
	})
	ctx := client.context()

	id := workflow.start(ctx, CancelDuringStepFlow{ key: flow_key(@FN) }) or { panic(err) }
	info, found := workflow.find(ctx, id) or { panic(err) }
	assert found
	assert info.status == .cancelled
	assert !logs.all().contains('a workflow step failed and will be tried again'), 'the cancelled run logged a retry warning:\n${logs.all()}'
}

// GeneratedTokenFlow waits for a token it generates.
struct GeneratedTokenFlow {
	key string
}

fn (f GeneratedTokenFlow) handle(mut run workflow.Run) !string {
	token := workflow.new_token[string](mut run)
	return workflow.wait_for(mut run, token)!
}

fn test_new_token_generates_deterministic_tokens() {
	client := workflow_client(workflow.define_with_output[GeneratedTokenFlow, string]())
	ctx := client.context()

	id := workflow.start(ctx, GeneratedTokenFlow{ key: flow_key(@FN) }) or { panic(err) }
	resumed := workflow.resume(ctx, workflow.token[string]('${id}.1'), 'approved') or { panic(err) }
	assert resumed == .delivered
	info, found := workflow.find(ctx, id) or { panic(err) }
	assert found
	assert info.status == .completed
	assert info.output == '"approved"'
}

fn test_workflow_store_names_a_store_of_laravel_or_of_a_package() {
	mut custom := workflow.new_memory_store()
	opts := laravel.Options{
		root:      '/nonexistent-laravel-root'
		workflows: [signup_flow()]
		register:  fn [mut custom] (mut app laravel.Registrar) {
			app.workflow_store('custom-workflow', custom)
		}
	}
	client := new(opts, env: {
		'APP_ENV':        'testing'
		'WORKFLOW_STORE': 'custom-workflow'
	})
	id := workflow.start(client.context(), SignupFlow{}) or { panic(err) }
	assert (custom.find(context.background(), id) or { panic(err) }).found, 'the run went to another store'

	// Tests keep their runs in memory of their own.
	isolated := new(opts, env: {
		'APP_ENV': 'testing'
	})
	_, found := workflow.find(isolated.context(), id) or { panic(err) }
	assert !found

	for env, want in {
		'WORKFLOW_STORE=redis':        'WORKFLOW_STORE is set to "redis", which isn\'t a workflow store: use database, memory, or custom-workflow, or set Options.workflow_store to a store of your own'
		'DB_WORKFLOW_CONNECTION=nope': 'DB_WORKFLOW_CONNECTION is set to "nope", which isn\'t a connection in config.database.connections'
	} {
		mut vars := {
			'APP_ENV':      'testing'
			'DATABASE_URL': 'sqlite::memory:'
		}
		vars[env.all_before('=')] = env.all_after('=')
		if env.starts_with('DB_') {
			vars['WORKFLOW_STORE'] = 'database'
		}
		try_new(opts, Setup{ env: vars }) or {
			assert err.msg().contains(want), err.msg()
			continue
		}
		assert false, 'the application started with ${env}'
	}
}

fn test_workflows_need_a_handle_and_names_of_their_own() {
	try_new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		workflows: [workflow.define[Receipt](), workflow.define_with_output[SignupFlow, int]()]
	}, Setup{}) or {
		assert err.msg().contains("workflow: laraveltest.Receipt isn't a workflow"), err.msg()
		assert err.msg().contains('workflow: the method laraveltest.SignupFlow.handle has the wrong signature'), err.msg()
		return
	}
	assert false, 'an application with broken workflows started'
}

// SampleWorkflow greets its name.
struct SampleWorkflow {
	name string
}

fn (w SampleWorkflow) handle(mut _ workflow.Run) !string {
	return 'hello ' + w.name
}

// The Go port's migrations_helpers_test.go: the framework's tables, made
// by their migration helpers, work.
fn test_the_framework_tables_migration_helpers_make_work() {
	flag := feature.define[feature.Global, bool]('migration_helper_flag', fn (_ context.Context, _ feature.Global) !bool {
		return true
	})
	client := new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		features:   [feature.Definition(flag)]
		workflows:  [workflow.define_with_output[SampleWorkflow, string]()]
		migrations: [
			db.Migration{
				name: '0001_01_01_000001_create_cache_table'
				run:  cache.create_tables
			},
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
			db.Migration{
				name: '0001_01_01_000003_create_sessions_table'
				run:  fn (ctx context.Context) ! {
					session.create_table(ctx, '')!
				}
			},
			db.Migration{
				name: '0001_01_01_000004_create_features_table'
				run:  feature.create_table
			},
			db.Migration{
				name: '0001_01_01_000005_create_workflow_tables'
				run:  workflow.create_tables
			},
		]
	}, env: {
		'APP_ENV':          'testing'
		'DATABASE_URL':     'sqlite::memory:'
		'CACHE_STORE':      'database'
		'SESSION_DRIVER':   'database'
		'FEATURE_STORE':    'database'
		'QUEUE_CONNECTION': 'database'
		'WORKFLOW_STORE':   'database'
	}, refresh_database: true)
	ctx := client.context()

	cache.put(ctx, 'k', 'v', time.minute) or { panic(err) }
	assert feature.active(ctx, flag) or { panic(err) }
	workflow.start(ctx, SampleWorkflow{ name: 'V' }) or { panic(err) }

	client.assert_database_count('sessions', 0)
	client.assert_database_count('jobs', 1)
	client.assert_database_count('failed_jobs', 0)
	client.assert_database_count('job_batches', 0)
	client.assert_database_count('job_batch_jobs', 0)
	client.assert_database_count('workflow_runs', 1)
}
