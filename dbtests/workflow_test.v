module main

import context
import os
import sync
import time
import laravel
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.eventtest
import laravel.laraveltest
import laravel.queue
import laravel.schema
import laravel.workflow
import laravel.workflowtest

// The Go port's workflows_test.go tests of the database workflow store:
// the store contract, a run that outlives its application, a start in a
// transaction, a worker that advances runs through the database queue,
// and a stale advance whose lease was taken over. Each runs on SQLite, in
// a file the test's applications share, and on each server whose URL is
// set.

struct FlowDatabase {
	name string
	url  string
}

fn flow_databases(test string) []FlowDatabase {
	return [
		FlowDatabase{'sqlite', 'sqlite:' +
			os.join_path(os.temp_dir(), 'workflowtest_${os.getpid()}_${test}.sqlite')},
		FlowDatabase{'postgres', os.getenv('LARAVEL_TEST_POSTGRES_URL')},
		FlowDatabase{'mysql', os.getenv('LARAVEL_TEST_MYSQL_URL')},
		FlowDatabase{'mariadb', os.getenv('LARAVEL_TEST_MARIADB_URL')},
	]
}

// remove_flow_files removes the SQLite database of the test called test.
fn remove_flow_files(test string) {
	path := flow_databases(test)[0].url.all_after('sqlite:')
	for suffix in ['', '-shm', '-wal'] {
		os.rm(path + suffix) or {}
	}
}

const flow_tables = ['workflow_runs', 'workflow_steps', 'workflow_waits', 'workflow_resumes',
	'workflow_attributes']

// open_flow_database opens url with the workflow store's tables, as the
// guide's migration creates them, under the prefix apptest_, and the
// queue's tables.
fn open_flow_database(url string) !context.Context {
	if url.starts_with('sqlite:') {
		os.rm(url.all_after('sqlite:')) or {}
	}
	database := db.open(
		drivers:     [sqlite.driver, postgres.driver, mysql.driver]
		connections: {
			'default': db.Connection{
				url: url
			}
		}
	)!
	ctx := db.with_database(context.background(), database)
	for name in flow_tables {
		schema.drop_if_exists(ctx, 'apptest_' + name)!
	}
	schema.create(ctx, 'apptest_workflow_runs', fn (mut table schema.Blueprint) {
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
	schema.create(ctx, 'apptest_workflow_steps', fn (mut table schema.Blueprint) {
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
	schema.create(ctx, 'apptest_workflow_waits', fn (mut table schema.Blueprint) {
		table.string('token').primary()
		table.string('run_id').length(36)
		table.integer('number').nullable()
		table.timestamp('resumed_at').nullable()
		table.index('run_id')
	})!
	schema.create(ctx, 'apptest_workflow_resumes', fn (mut table schema.Blueprint) {
		table.string('run_id').length(36)
		table.string('token')
		table.big_integer('number')
		table.long_text('value')
		table.timestamp('created_at')
		table.primary('run_id', 'token', 'number')
	})!
	schema.create(ctx, 'apptest_workflow_attributes', fn (mut table schema.Blueprint) {
		table.string('run_id').length(36)
		table.string('name')
		table.string('value')
		table.primary('run_id', 'name')
		table.index('name', 'value')
	})!
	db.exec(ctx, 'drop table if exists jobs')!
	db.exec(ctx, 'drop table if exists failed_jobs')!
	db.exec(ctx, 'drop table if exists job_batch_jobs')!
	db.exec(ctx, 'drop table if exists job_batches')!
	queue.create_tables(ctx)!
	return ctx
}

// flow_app is an application on url whose workflows keep their runs in
// the apptest_ tables, and whose jobs go to the queue connection.
fn flow_app(url string, connection string, definitions ...workflow.Definition) &laraveltest.Client {
	return laraveltest.new(flow_options(url, connection, ...definitions), keep_clients: true)
}

fn flow_options(url string, connection string, definitions ...workflow.Definition) laravel.Options {
	return laravel.Options{
		root:           '/nonexistent-laravel-root'
		drivers:        [sqlite.driver, postgres.driver, mysql.driver]
		workflows:      definitions
		workflow_store: workflow.Store(workflow.new_database_store('').with_prefix('apptest_'))
		env:            {
			'APP_ENV':          'testing'
			'DATABASE_URL':     url
			'QUEUE_CONNECTION': connection
		}
	}
}

// Flow notes are what the test workflows write down, by key.
@[heap]
struct FlowNotes {
mut:
	mu &sync.Mutex = sync.new_mutex()
	m  map[string][]string
}

const flow_notes = &FlowNotes{}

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

struct Receipt {
	id     string
	amount int
}

// CheckoutFlow charges, sleeps a day, and ships, noting every step it
// runs under key. Its charge fails fail_charge times first.
struct CheckoutFlow {
	key         string
	fail_charge int
}

fn (c CheckoutFlow) handle(mut run workflow.Run) !string {
	flow_note(c.key, 'handle')
	charged := workflow.step[Receipt](mut run, 'charge', fn [c] (_ context.Context) !Receipt {
		n := flow_note(c.key, 'charge')
		if n <= c.fail_charge {
			return error('the gateway timed out on try ${n}')
		}
		return Receipt{
			id:     're_1'
			amount: 4200
		}
	}, tries: 3, backoff: [time.minute, 5 * time.minute])!
	run.sleep(24 * time.hour)!
	run.do('ship', fn [c] (_ context.Context) ! {
		flow_note(c.key, 'ship')
	})!
	return charged.id
}

fn decision_token(expense int) workflow.Token[string] {
	return workflow.token[string]('expenses.${expense}.decision')
}

// ApprovalFlow waits up to three days for a decision on its expense.
struct ApprovalFlow {
	key     string
	expense int
}

fn (a ApprovalFlow) handle(mut run workflow.Run) !string {
	decided := workflow.wait_within(mut run, decision_token(a.expense), 72 * time.hour)!
	if !decided.ok {
		return 'expired'
	}
	return decided.value
}

// SignupFlow sleeps an hour.
struct SignupFlow {
	key string
}

fn (s SignupFlow) workflow_name() string {
	return 'signup'
}

fn (s SignupFlow) handle(mut run workflow.Run) ! {
	run.sleep(time.hour, name: 'grace period')!
}

fn test_the_database_store_keeps_the_store_contract() {
	defer {
		remove_flow_files(@FN)
	}
	for d in flow_databases(@FN) {
		if d.url == '' {
			continue
		}
		ctx := open_flow_database(d.url) or { panic('${d.name}: ${err.msg()}') }
		mut store := workflow.Store(workflow.new_database_store('').with_prefix('apptest_'))
		workflowtest.store_contract(ctx, mut store)
	}
}

fn test_a_run_in_the_database_store_survives_a_new_application() {
	defer {
		remove_flow_files(@FN)
	}
	for d in flow_databases(@FN) {
		if d.url == '' {
			continue
		}
		open_flow_database(d.url) or { panic('${d.name}: ${err.msg()}') }
		definitions := [workflow.define_with_output[CheckoutFlow, string](),
			workflow.define_with_output[ApprovalFlow, string]()]
		key := '${d.name}-${time.now().unix_nano()}'
		client := flow_app(d.url, 'sync', ...definitions)
		ctx := client.context()

		id := workflow.attribute('order', '5').start(ctx, CheckoutFlow{ key: key, fail_charge: 1 }) or {
			panic('${d.name}: ${err.msg()}')
		}
		waiting := workflow.start(ctx, ApprovalFlow{ key: key, expense: 40 }) or {
			panic('${d.name}: ${err.msg()}')
		}

		later := flow_app(d.url, 'sync', ...definitions)
		later.travel_to(client.now().add(time.hour))
		later.command('workflow:recover').assert_successful().assert_error_output_contains('1 workflow run woken.')
		later.command('workflow:show ${id}').assert_successful().assert_output_contains('Status    waiting').assert_output_contains('Attribute order=5').assert_output_contains('sleep 1')
		workflow.resume(later.context(), decision_token(40), 'approved') or {
			panic('${d.name}: ${err.msg()}')
		}
		later.travel(25 * time.hour)
		later.command('workflow:recover').assert_successful()

		lctx := later.context()
		info, _ := workflow.find(lctx, id) or { panic('${d.name}: ${err.msg()}') }
		assert info.status == .completed, '${d.name}: the checkout is ${info.status}'
		assert info.output == '"re_1"'
		charge := info.step(.step, 'charge') or { panic('${d.name}: the charge is missing') }
		assert charge.tries == 2, '${d.name}: the charge was tried ${charge.tries} times, want 2'
		decided, _ := workflow.find(lctx, waiting) or { panic('${d.name}: ${err.msg()}') }
		assert decided.status == .completed, '${d.name}: the approval is ${decided.status}'
		assert decided.output == '"approved"'
		assert flow_noted(key).filter(it == 'ship').len == 1
	}
}

fn test_a_start_in_a_transaction_waits_for_the_commit() {
	defer {
		remove_flow_files(@FN)
	}
	for d in flow_databases(@FN) {
		if d.url == '' {
			continue
		}
		open_flow_database(d.url) or { panic('${d.name}: ${err.msg()}') }
		client := flow_app(d.url, 'sync', workflow.define[SignupFlow]())
		ctx := client.context()

		db.transaction(ctx, fn [d] (ctx context.Context) ! {
			started := workflow.start_once(ctx, 'users.1', SignupFlow{})!
			assert started.outcome == .on_commit, '${d.name}: start_once in a transaction returned ${started}'
			return error('roll back')
		}) or { assert err.msg() == 'roll back', '${d.name}: ${err.msg()}' }
		client.command('workflow:list').assert_error_output_contains('No workflow runs found.')

		mut started := &StartedRun{}
		db.transaction(ctx, fn [mut started] (ctx context.Context) ! {
			started.id = workflow.start_once(ctx, 'users.1', SignupFlow{})!.id
		}) or { panic('${d.name}: ${err.msg()}') }
		info, found := workflow.find(ctx, started.id) or { panic('${d.name}: ${err.msg()}') }
		assert found, '${d.name}: the committed run is missing'
		assert info.status == .waiting, '${d.name}: the committed run is ${info.status}'

		fake := workflowtest.new(ctx)
		db.transaction(ctx, fn [d, fake] (ctx context.Context) ! {
			faked := workflow.start_once(ctx, 'users.2', SignupFlow{})!
			assert faked.outcome == .on_commit, '${d.name}: the faked start_once returned ${faked}'
			fake.assert_nothing_started()
		}) or { panic('${d.name}: ${err.msg()}') }
		fake.assert_started_times[SignupFlow](1)
	}
}

@[heap]
struct StartedRun {
mut:
	id workflow.RunID
}

fn test_a_worker_advances_a_run_through_the_database_queue() {
	defer {
		remove_flow_files(@FN)
	}
	for d in flow_databases(@FN) {
		if d.url == '' {
			continue
		}
		open_flow_database(d.url) or { panic('${d.name}: ${err.msg()}') }
		client := flow_app(d.url, 'database', workflow.define_with_output[CheckoutFlow, string]())
		ctx := client.context()
		key := '${d.name}-${time.now().unix_nano()}'

		id := workflow.start(ctx, CheckoutFlow{ key: key }) or { panic('${d.name}: ${err.msg()}') }
		client.assert_database_count('jobs', 1)
		client.command('queue:work --stop-when-empty').assert_successful()
		mut info, _ := workflow.find(ctx, id) or { panic('${d.name}: ${err.msg()}') }
		assert info.status == .waiting, '${d.name}: the run is ${info.status} after its first advance'
		client.assert_database_count('jobs', 1)

		client.travel(24 * time.hour + time.minute)
		client.command('queue:work --stop-when-empty').assert_successful()
		info, _ = workflow.find(ctx, id) or { panic('${d.name}: ${err.msg()}') }
		assert info.status == .completed, '${d.name}: the run is ${info.status} after its sleep'
		client.assert_database_count('jobs', 0)
	}
}

// TakeoverGate holds a FencedFlow's two tries until the test lets each
// one go on.
@[heap]
struct TakeoverGate {
mut:
	mu              &sync.Mutex = sync.new_mutex()
	attempts        int
	first_entered   chan bool = chan bool{cap: 1}
	first_continue  chan bool = chan bool{cap: 1}
	second_entered  chan bool = chan bool{cap: 1}
	second_continue chan bool = chan bool{cap: 1}
}

fn (mut g TakeoverGate) attempt() int {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	g.attempts++
	return g.attempts
}

@[heap]
struct TakeoverGates {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	gates map[string]&TakeoverGate
}

const takeover_gates = &TakeoverGates{}

fn takeover_gate(key string) ?&TakeoverGate {
	mut g := takeover_gates
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	return g.gates[key] or { return none }
}

fn add_takeover_gate(key string, gate &TakeoverGate) {
	mut g := takeover_gates
	g.mu.lock()
	g.gates[key] = gate
	g.mu.unlock()
}

// FencedFlow runs a step whose first try stalls past its lease.
struct FencedFlow {
	key string
}

fn (f FencedFlow) workflow_name() string {
	return 'fenced.run'
}

fn (f FencedFlow) handle(mut run workflow.Run) !string {
	mut gate := takeover_gate(f.key) or { return error('missing takeover gate for ${f.key}') }
	label := workflow.step[string](mut run, 'work', fn [mut gate] (_ context.Context) !string {
		if gate.attempt() == 1 {
			gate.first_entered <- true
			_ := <-gate.first_continue
			return 'stale'
		}
		gate.second_entered <- true
		_ := <-gate.second_continue
		return 'current'
	})!
	run.set_attribute('writer', label)
	return label
}

fn test_a_stale_advance_whose_lease_was_taken_over_cannot_overwrite_the_run() {
	defer {
		remove_flow_files(@FN)
	}
	for d in flow_databases(@FN) {
		if d.url == '' {
			continue
		}
		open_flow_database(d.url) or { panic('${d.name}: ${err.msg()}') }
		client := flow_app(d.url, 'database', workflow.define_with_output[FencedFlow, string]())
		ctx := client.context()
		events := eventtest.new(ctx)

		key := '${d.name}-${time.now().unix_nano()}'
		mut gate := &TakeoverGate{}
		add_takeover_gate(key, gate)

		id := workflow.start(ctx, FencedFlow{ key: key }) or { panic('${d.name}: ${err.msg()}') }

		first := spawn fn [client] () laraveltest.CommandResult {
			return client.command('queue:work --stop-when-empty --max-jobs=1')
		}()
		_ := <-gate.first_entered

		// The first worker stalls past its lease, so recovering queues
		// another advance.
		expired := time.unix(1_000_000_000)
		db.table('apptest_workflow_runs').where('id', '=', id).update(db.writer(ctx), {
			'leased_until': db.Value(expired)
		}) or { panic('${d.name}: ${err.msg()}') }
		client.command('workflow:recover').assert_successful()

		second := spawn fn [client] () laraveltest.CommandResult {
			return client.command('queue:work --stop-when-empty --max-jobs=1')
		}()
		_ := <-gate.second_entered

		// The stale worker goes on while the second still holds the run.
		gate.first_continue <- true
		first.wait().assert_successful()

		during, found := workflow.find(ctx, id) or { panic('${d.name}: ${err.msg()}') }
		assert found
		assert during.status == .running, '${d.name}: the stale worker changed the run to ${during.status}'
		assert during.steps.len == 0, '${d.name}: the stale worker recorded steps ${during.steps}'
		assert during.attributes.len == 0, '${d.name}: the stale worker wrote attributes ${during.attributes}'

		gate.second_continue <- true
		second.wait().assert_successful()

		finished, _ := workflow.find(ctx, id) or { panic('${d.name}: ${err.msg()}') }
		assert finished.status == .completed, '${d.name}: the run is ${finished.status}'
		assert finished.output == '"current"'
		assert finished.attributes['writer'] or { '' } == 'current'
		outputs := db.table('apptest_workflow_steps').where('run_id', '=', id).where('name',
			'=', 'work').pluck[string](db.writer(ctx), 'output') or {
			panic('${d.name}: ${err.msg()}')
		}
		assert outputs == ['"current"'], '${d.name}: the recorded outputs are ${outputs}'
		events.assert_dispatched_times[workflow.RunCompleted](1)
	}
}
