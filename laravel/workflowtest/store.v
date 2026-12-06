module workflowtest

import context
import time
import laravel.workflow

// store_contract verifies that store implements the full workflow.Store
// contract: exclusive run leases, token ownership by one unfinished run,
// resumes that reach only the token's owner, ordered inbox numbering,
// unique keys for active runs, filtering, retries, cancellation, pruning,
// and purging sensitive run data. Pass an empty store to test a custom
// implementation:
//
//	fn test_dynamo_store() {
//		mut store := dynamo.new_store(test_table())
//		workflowtest.store_contract(context.background(), mut store)
//	}
//
// Every store method receives ctx, such as a test client context bound to
// a test database. A broken part of the contract panics with what broke.
pub fn store_contract(ctx context.Context, mut store workflow.Store) {
	mut c := Contract{
		ctx:   ctx
		store: store
		now:   time.unix_milli(1_800_000_000_000)
	}
	c.leases_and_journal()
	c.token_ownership()
	c.unique_keys()
	c.purging()
	c.lease_fencing()
}

struct Contract {
	ctx context.Context
	now time.Time
mut:
	store workflow.Store
}

fn (c &Contract) new_run(id workflow.RunID) workflow.NewRun {
	return workflow.NewRun{
		id:         id
		workflow:   'orders.checkout'
		input:      '{"order_id":1}'
		context:    '{}'
		connection: 'sync'
		queue:      'default'
		created_at: c.now
		wake_at:    c.now
		attributes: {
			'tenant': 'acme'
		}
	}
}

fn ids(runs []workflow.RunRecord) []workflow.RunID {
	return runs.map(it.id)
}

fn expect(ok bool, message string) {
	if !ok {
		panic('workflowtest: the store breaks the contract: ${message}')
	}
}

fn failed(err IError) {
	panic('workflowtest: ${err.msg()}')
}

fn (mut c Contract) claimed(id workflow.RunID) workflow.Claim {
	claim := c.store.claim(c.ctx, id, 0) or {
		failed(err)
		return workflow.Claim{}
	}
	expect(claim.state == .claimed, 'a run whose lease ran out is claimed, but the claim is ${claim.state}')
	expect(claim.lease != '', 'a claimed run must receive a non-empty lease token')
	return claim
}

fn (mut c Contract) wait(id workflow.RunID, lease workflow.Lease, token string, number int) workflow.Received {
	return c.store.wait(c.ctx, id, lease, token, number) or {
		failed(err)
		return workflow.Received{}
	}
}

fn (mut c Contract) record_err(id workflow.RunID, lease workflow.Lease, entry workflow.Entry) ?IError {
	c.store.record(c.ctx, id, lease, entry) or { return err }
	return none
}

fn (mut c Contract) wait_err(id workflow.RunID, lease workflow.Lease, token string) ?IError {
	c.store.wait(c.ctx, id, lease, token, 1) or { return err }
	return none
}

fn (mut c Contract) stop_waiting_err(id workflow.RunID, lease workflow.Lease, token string) ?IError {
	c.store.stop_waiting(c.ctx, id, lease, token) or { return err }
	return none
}

fn (mut c Contract) set_attributes_err(id workflow.RunID, lease workflow.Lease, attributes map[string]string) ?IError {
	c.store.set_attributes(c.ctx, id, lease, attributes) or { return err }
	return none
}

fn (mut c Contract) renew_err(id workflow.RunID, lease workflow.Lease) ?IError {
	c.store.renew(c.ctx, id, lease, time.minute) or { return err }
	return none
}

fn (mut c Contract) release_err(id workflow.RunID, lease workflow.Lease, outcome workflow.Outcome) ?IError {
	c.store.release(c.ctx, id, lease, outcome, c.now) or { return err }
	return none
}

fn lease_lost(err ?IError, what string) {
	if e := err {
		expect(e is workflow.LeaseLostError, '${what} must return a LeaseLostError, got ${e}')
		return
	}
	expect(false, '${what} must return a LeaseLostError, got none')
}

// resume resumes token with value, and returns the owner and whether it's
// due.
fn (mut c Contract) resume(token string, value string) workflow.Resumed {
	return c.store.resume(c.ctx, token, value) or {
		failed(err)
		return workflow.Resumed{}
	}
}

// owned checks that err reports token owned by owner.
fn owned(err ?IError, token string, owner workflow.RunID, what string) {
	e := err or {
		expect(false, '${what} fails with the token\'s owner, but it returned none')
		return
	}
	if e is workflow.TokenOwnedError {
		expect(e.token == token && e.owner == owner, '${what} fails with the token\'s owner, but it returned ${e}')
		return
	}
	expect(false, '${what} fails with the token\'s owner, but it returned ${e}')
}

fn (mut c Contract) create(run workflow.NewRun) workflow.RunID {
	return c.store.create(c.ctx, run) or {
		failed(err)
		return ''
	}
}

fn (mut c Contract) claim(id workflow.RunID, lease time.Duration) workflow.Claim {
	return c.store.claim(c.ctx, id, lease) or {
		failed(err)
		return workflow.Claim{}
	}
}

fn (mut c Contract) find(id workflow.RunID) workflow.Found {
	return c.store.find(c.ctx, id) or {
		failed(err)
		return workflow.Found{}
	}
}

fn (mut c Contract) entries(id workflow.RunID) []workflow.Entry {
	return c.store.entries(c.ctx, id) or {
		failed(err)
		return []
	}
}

fn (mut c Contract) overdue(now time.Time) []workflow.RunRecord {
	return c.store.overdue(c.ctx, now) or {
		failed(err)
		return []
	}
}

fn (mut c Contract) waiting(token string) workflow.Waiter {
	return c.store.waiting(c.ctx, token) or {
		failed(err)
		return workflow.Waiter{}
	}
}

fn (mut c Contract) list(filter workflow.Filter) []workflow.RunRecord {
	return c.store.list(c.ctx, filter) or {
		failed(err)
		return []
	}
}

fn (mut c Contract) cancel(id workflow.RunID, reason string) bool {
	return c.store.cancel(c.ctx, id, reason, c.now) or {
		failed(err)
		return false
	}
}

fn (mut c Contract) retry(id workflow.RunID) bool {
	return c.store.retry(c.ctx, id, c.now) or {
		failed(err)
		return false
	}
}

fn (mut c Contract) prune(before time.Time) i64 {
	return c.store.prune(c.ctx, before) or {
		failed(err)
		return 0
	}
}

fn (mut c Contract) leases_and_journal() {
	ctx := c.ctx
	id := workflow.RunID('0190a000-0000-7000-8000-000000000001')

	existing := c.create(c.new_run(id))
	expect(existing == '', 'a run without a unique key is created, but create returned "${existing}"')

	claim := c.claim(id, time.minute)
	expect(claim.state == .claimed, 'the first claim takes the lease')
	expect(claim.lease != '', 'the first claim returns a non-empty lease token')
	expect(claim.run.status == .running && claim.run.input == '{"order_id":1}'
		&& claim.entries.len == 0, 'a claimed run is running with its input and no entries, but it\'s ${claim}')
	expect(claim.run.attributes['tenant'] or { '' } == 'acme', 'a run keeps the attributes it started with')
	expect(c.claim(id, time.minute).state == .held, 'a second claim finds the lease held')
	mut lease := claim.lease

	entry := workflow.Entry{
		kind:       .step
		name:       'charge card'
		status:     .pending
		tries:      1
		error:      'declined'
		wake_at:    c.now
		started_at: c.now
	}
	c.store.record(ctx, id, lease, entry) or { failed(err) }
	completed := workflow.Entry{
		...entry
		status:      .completed
		tries:       2
		output:      '"re_1"'
		error:       ''
		finished_at: c.now
	}
	c.store.record(ctx, id, lease, completed) or { failed(err) }
	entries := c.entries(id)
	expect(entries.len == 1 && entries[0].status == .completed && entries[0].tries == 2
		&& entries[0].output == '"re_1"' && entries[0].error == '', 'an entry replaces its namesake, but the entries are ${entries}')

	// A resume for a token that no run owns keeps nothing, and a wait
	// claims the token.
	mut resumed := c.resume('late', '1')
	expect(resumed.owner == '', 'a resume for a token no run owns finds no run, but it found "${resumed.owner}"')
	mut received := c.wait(id, lease, 'late', 1)
	expect(!received.ok, 'a wait gets none of the values sent before the run owned the token')
	mut waiter := c.waiting('late')
	expect(waiter.found && waiter.id == id, 'the run waits for late')
	resumed = c.resume('late', '2')
	expect(resumed.owner == id && resumed.due, 'a resume returns the owner that waits, due')
	received = c.wait(id, lease, 'late', 1)
	expect(received.ok && received.value == '2', 'the wait gets the value')
	waiter = c.waiting('late')
	expect(!waiter.found, "a run that took its value doesn't wait")

	// The run still owns the token, so a value that arrives while it
	// doesn't wait queues on it, and an inbox reads on by number.
	resumed = c.resume('late', '3')
	expect(resumed.owner == id && !resumed.due, "a value for an owner that doesn't wait is queued")
	received = c.wait(id, lease, 'late', 2)
	expect(received.ok && received.value == '3', 'an inbox reads the second value')
	received = c.wait(id, lease, 'late', 3)
	expect(!received.ok, "the third value hasn't arrived")
	resumed = c.resume('late', '4')
	expect(resumed.owner == id && resumed.due, 'a resume returns the owner that waits for its number, due')
	received = c.wait(id, lease, 'timeout', 1)
	expect(!received.ok, 'no value has arrived for timeout')
	c.store.stop_waiting(ctx, id, lease, 'timeout') or { failed(err) }
	resumed = c.resume('timeout', '5')
	expect(resumed.owner == id && !resumed.due, "a run that stopped waiting still owns the token, but isn't due")

	c.store.release(ctx, id, lease, workflow.Outcome{ status: .waiting }, c.now) or { failed(err) }
	lease_lost(c.release_err(id, lease, workflow.Outcome{ status: .waiting }), 'releasing an already released run')
	mut overdue := ids(c.overdue(c.now))
	expect(overdue == [id], "a value the run waits for and hasn't read is due, but the overdue runs are ${overdue}")

	// Reading the value ends the wait, so the run is no longer due.
	lease = c.claimed(id).lease
	received = c.wait(id, lease, 'late', 3)
	expect(received.ok && received.value == '4', 'the wait gets the fourth value')
	c.store.release(ctx, id, lease, workflow.Outcome{ status: .waiting }, c.now) or { failed(err) }
	expect(c.overdue(c.now).len == 0, "taken values aren't due")
	lease = c.claimed(id).lease
	c.store.set_attributes(ctx, id, lease, {
		'tenant': 'acme'
		'phase':  'billing'
	}) or { failed(err) }
	c.store.release(ctx, id, lease, workflow.Outcome{
		status: .failed
		error:  'the step `charge card` failed'
	}, c.now) or { failed(err) }
	expect(c.claim(id, time.minute).state == .ended, "a failed run can't be claimed")
	resumed = c.resume('late', '6')
	expect(resumed.owner == '', 'a failed run gives up its tokens')

	mut filter := workflow.Filter{
		status:     .failed
		attributes: {
			'phase': 'billing'
		}
		limit:      10
	}
	listed := c.list(filter)
	expect(ids(listed) == [id] && listed[0].attributes.len == 2, 'a filter selects runs by status and attributes, but it selected ${listed}')
	mut attributes := filter.attributes.clone()
	attributes['tenant'] = 'other'
	filter = workflow.Filter{
		...filter
		attributes: attributes
	}
	expect(c.list(filter).len == 0, 'every attribute must match')

	expect(c.retry(id), 'a failed run is retried')
	mut found := c.find(id).run
	expect(found.status == .pending && found.error == '', 'a retried run is pending without its error')
	expect(c.overdue(c.now).len == 1, 'a retried run is due')
	lease = c.claimed(id).lease
	received = c.wait(id, lease, 'late', 1)
	expect(received.ok && received.value == '2', 'a retried run claims its token again and reads its values again')

	expect(c.cancel(id, 'closed'), 'an unfinished run is cancelled')
	expect(!c.cancel(id, ''), "a cancelled run isn't cancelled again")
	lease_lost(c.renew_err(id, lease), 'renewing after cancellation')
	found = c.find(id).run
	expect(found.status == .cancelled && found.error == 'closed', 'a cancelled run keeps its reason')
	resumed = c.resume('late', '7')
	expect(resumed.owner == '', 'a cancelled run gives up its tokens')

	expect(c.prune(c.now) == 0, "a run that finished at now isn't before it")
	expect(c.prune(c.now.add(time.second)) == 1, 'a finished run is pruned')
	expect(!c.find(id).found, 'a pruned run is gone')
}

fn (mut c Contract) token_ownership() {
	ctx := c.ctx
	token := 'expenses.5.decision'
	owner := workflow.RunID('0190a000-0000-7000-8000-000000000006')
	rival := workflow.RunID('0190a000-0000-7000-8000-000000000007')
	later := workflow.RunID('0190a000-0000-7000-8000-000000000008')
	claiming := fn [c, token] (id workflow.RunID) workflow.NewRun {
		return workflow.NewRun{
			...c.new_run(id)
			tokens: [token]
		}
	}

	// One unfinished run owns a token at a time, from its start when it
	// claims the token there.
	c.create(claiming(owner))
	mut resumed := c.resume(token, '"early"')
	expect(resumed.owner == owner && !resumed.due, 'a run that claims a token at its start keeps the values sent before it waits')
	mut problem := ?IError(none)
	c.store.create(ctx, claiming(rival)) or { problem = err }
	owned(problem, token, owner, 'creating a run that claims an owned token')
	expect(!c.find(rival).found, "a run whose token was owned isn't saved")
	c.create(c.new_run(later))
	later_lease := c.claim(later, time.minute).lease
	problem = none
	c.store.wait(ctx, later, later_lease, token, 1) or { problem = err }
	owned(problem, token, owner, 'waiting for an owned token')
	owner_lease := c.claimed(owner).lease
	mut received := c.wait(owner, owner_lease, token, 1)
	expect(received.ok && received.value == '"early"', 'the owner reads the value sent before it waited')
	c.store.release(ctx, owner, owner_lease, workflow.Outcome{
		status: .completed
		output: 'null'
	}, c.now) or { failed(err) }

	// A finished run gives the token up, so a stale value reaches no later
	// run.
	resumed = c.resume(token, '"stale"')
	expect(resumed.owner == '', 'a resume after the owner finished finds no run, but it found "${resumed.owner}"')
	received = c.wait(later, later_lease, token, 1)
	expect(!received.ok, 'a later run claims the token and reads none of the old values')
	waiter := c.waiting(token)
	expect(waiter.found && waiter.id == later, 'the later run waits for the token')
	expect(c.cancel(later, ''), 'the later run is cancelled')
}

fn (mut c Contract) unique_keys() {
	first := workflow.RunID('0190a000-0000-7000-8000-000000000002')
	second := workflow.RunID('0190a000-0000-7000-8000-000000000003')
	third := workflow.RunID('0190a000-0000-7000-8000-000000000004')
	unique := fn [c] (id workflow.RunID) workflow.NewRun {
		return workflow.NewRun{
			...c.new_run(id)
			unique: 'orders.42'
		}
	}

	expect(c.create(unique(first)) == '', 'the first run with a key is created')
	expect(c.create(unique(second)) == first, 'a second run with the key returns the first')
	expect(!c.find(second).found, "a run whose key was held isn't saved")
	expect(c.cancel(first, ''), 'the run holding the key is cancelled')
	expect(c.create(unique(third)) == '', 'a finished run gives up its key')
}

fn (mut c Contract) purging() {
	ctx := c.ctx
	id := workflow.RunID('0190a000-0000-7000-8000-000000000005')
	c.create(workflow.NewRun{
		...c.new_run(id)
		purge: true
	})
	lease := c.claimed(id).lease
	step := workflow.Entry{
		kind:        .step
		name:        'read bank details'
		status:      .completed
		tries:       1
		output:      '"DE89"'
		started_at:  c.now
		finished_at: c.now
	}
	c.store.record(ctx, id, lease, step) or { failed(err) }
	c.store.release(ctx, id, lease, workflow.Outcome{ status: .failed, error: 'secret' },
		c.now) or { failed(err) }

	record := c.find(id).run
	expect(record.status == .failed && record.input == workflow.purged_input && record.error == ''
		&& record.attributes.len == 1, "a purged run loses its data but keeps its attributes, but it's ${record}")
	entries := c.entries(id)
	expect(entries.len == 1 && entries[0].name == 'read bank details' && entries[0].output == '',
		"a purged run's entries lose their outputs, but they're ${entries}")
	expect(!c.retry(id), "a purged run can't be retried")
}

fn (mut c Contract) lease_fencing() {
	ctx := c.ctx
	id := workflow.RunID('0190a000-0000-7000-8000-000000000009')

	c.create(c.new_run(id))
	stale := c.claimed(id).lease
	current_claim := c.claim(id, time.minute)
	expect(current_claim.state == .claimed, 'a second worker reclaims an expired lease')
	current := current_claim.lease
	expect(stale != current, 'each claim must issue a distinct lease token')

	current_step := workflow.Entry{
		kind:        .step
		name:        'charge'
		status:      .completed
		tries:       1
		output:      '"current"'
		started_at:  c.now
		finished_at: c.now
	}
	stale_step := workflow.Entry{
		...current_step
		output: '"stale"'
	}
	c.store.record(ctx, id, current, current_step) or { failed(err) }
	c.store.set_attributes(ctx, id, current, {
		'owner': 'current'
	}) or { failed(err) }
	received := c.wait(id, current, 'fenced.active', 1)
	expect(!received.ok, 'current worker waits on fenced.active')

	lease_lost(c.record_err(id, stale, stale_step), 'stale record')
	lease_lost(c.record_err(id, '', stale_step), 'empty-lease record')
	entries := c.entries(id)
	expect(entries.len == 1 && entries[0].output == '"current"', 'stale record must not overwrite entries, got ${entries}')

	lease_lost(c.wait_err(id, stale, 'fenced.stale'), 'stale wait')
	expect(!c.waiting('fenced.stale').found, 'stale wait must not claim a token')

	lease_lost(c.stop_waiting_err(id, stale, 'fenced.active'), 'stale stop_waiting')
	waiter := c.waiting('fenced.active')
	expect(waiter.found && waiter.id == id, 'stale stop_waiting must not clear the active wait')

	lease_lost(c.set_attributes_err(id, stale, {
		'owner': 'stale'
	}), 'stale set_attributes')
	found := c.find(id).run
	expect(found.attributes['owner'] or { '' } == 'current', 'stale set_attributes must not overwrite attributes, got ${found.attributes}')

	lease_lost(c.renew_err(id, stale), 'stale renew')
	lease_lost(c.release_err(id, stale, workflow.Outcome{
		status: .completed
		output: '"stale"'
	}), 'stale release(completed)')
	lease_lost(c.release_err(id, stale, workflow.Outcome{ status: .waiting }), 'stale release(waiting)')
	lease_lost(c.release_err(id, '', workflow.Outcome{
		status: .completed
		output: '"empty"'
	}), 'empty-lease release')
	expect(c.find(id).run.status == .running, 'stale release must leave the run running')

	c.store.renew(ctx, id, current, time.minute) or { failed(err) }
	c.store.release(ctx, id, current, workflow.Outcome{
		status: .completed
		output: '"current"'
	}, c.now) or { failed(err) }
	finished := c.find(id).run
	expect(finished.status == .completed && finished.output == '"current"', 'current worker completes the run, got ${finished}')

	lease_lost(c.renew_err(id, current), 'renew after release')
	lease_lost(c.stop_waiting_err(id, current, 'fenced.active'), 'stop_waiting after release')
	lease_lost(c.wait_err(id, current, 'fenced.after'), 'wait after release')
	lease_lost(c.set_attributes_err(id, current, map[string]string{}), 'set_attributes after release')
}
