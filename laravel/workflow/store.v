module workflow

import context
import time
import laravel.str

// Store persists workflow runs, their journal entries, and the resume
// values they wait on. Laravel handles replay, retries, JSON encoding and
// job scheduling, so a Store only stores opaque JSON strings and enforces
// lease, token and resume atomicity.
//
// A token belongs to one unfinished run at a time. A run claims a token
// when it starts with the token in NewRun.tokens, or when it first waits
// for the token with Store.wait, and gives up its tokens when it
// completes, fails, or is cancelled. Store.resume adds its value to the
// list the token's owner keeps for that token, numbered from 1 in the
// order the values arrived. When no unfinished run owns the token, the
// store keeps nothing. A single wait reads value 1, while an inbox reads
// values 1, 2, 3, and so on. Reading does not remove values, so crashed
// advances can replay safely.
//
// Implementations must guarantee four atomic invariants, and fence every
// in-advance write with the Lease returned by Store.claim:
//
//   - Of two concurrent Store.claim calls for one run, only one obtains
//     the lease, with a distinct Lease token.
//   - Of two unfinished runs that claim one token, with Store.create or
//     Store.wait, only one owns it. The other gets a TokenOwnedError
//     naming the owner.
//   - Concurrent Store.resume calls for one token assign distinct
//     sequence numbers to their values.
//   - A concurrent Store.wait and Store.resume for one token cannot miss
//     each other: either resume reports the owner due or wait returns the
//     value.
//
// Leases use the system clock rather than the application's testable
// clock so time travel in tests does not prematurely expire an active
// lease. Verify custom implementations with workflowtest.store_contract.
pub interface Store {
mut:
	// create saves a new run as pending, as new_record builds it, owning
	// run.tokens. When run.unique is set and an unfinished run already
	// holds that key, it saves nothing and returns that run's ID. Of two
	// calls with one key, only one may save its run. A run holds its key
	// until it completes, fails, or is cancelled. When an unfinished run
	// owns one of run.tokens, create saves nothing and returns a
	// TokenOwnedError.
	create(ctx context.Context, run NewRun) !RunID
	// claim takes the run's lease for lease, marks the run running, mints
	// a distinct Lease fencing token, and returns it with the run and its
	// entries. A lease that has run out counts as given up. Of two calls
	// for one run, only one may claim it.
	claim(ctx context.Context, id RunID, lease time.Duration) !Claim
	// record saves an entry, in place of the run's entry of the same kind
	// and name. It returns LeaseLostError, and saves nothing, when the run
	// isn't running or lease is no longer the run's active lease, such as
	// after a cancel or another worker claiming an expired lease.
	record(ctx context.Context, id RunID, lease Lease, entry Entry) !
	// wait claims the token for the run, notes that the run waits for the
	// value numbered number that it keeps for the token, and returns that
	// value when it has arrived. It returns LeaseLostError, and changes
	// nothing, when the run isn't running or lease is no longer active.
	// When another unfinished run owns the token, wait changes nothing and
	// returns a TokenOwnedError. A run that gets its value no longer waits
	// for the token, but still owns it. A run waits for one value of a
	// token at a time, so a later wait for the same token replaces the
	// number it waits for.
	wait(ctx context.Context, id RunID, lease Lease, token string, number int) !Received
	// stop_waiting notes that the run no longer waits for token, because
	// its wait timed out. The run still owns the token. It returns
	// LeaseLostError, and changes nothing, when the run isn't running or
	// lease is no longer active.
	stop_waiting(ctx context.Context, id RunID, lease Lease, token string) !
	// resume adds value to the end of the list that the token's owner
	// keeps for the token, numbered one past the last, and returns the
	// owner. It reports due when the owner waits for a number up to the
	// value's, so the owner should advance. When no unfinished run owns the
	// token, resume keeps nothing and returns an empty owner.
	resume(ctx context.Context, token string, value string) !Resumed
	// waiting returns the run that owns token and waits for a value of it
	// now, with found false when no run does.
	waiting(ctx context.Context, token string) !Waiter
	// set_attributes replaces the run's attributes. It returns
	// LeaseLostError, and saves nothing, when the run isn't running or
	// lease is no longer active.
	set_attributes(ctx context.Context, id RunID, lease Lease, attributes map[string]string) !
	// renew extends the run's lease to duration from now, while an advance
	// is still running. It returns LeaseLostError, and changes nothing,
	// when the run isn't running or lease is no longer active.
	renew(ctx context.Context, id RunID, lease Lease, duration time.Duration) !
	// release saves how an advance ended at now, as RunRecord.end applies
	// it, and gives up the lease. A run that ends no longer waits, and
	// gives up its unique key and its tokens. A completed run loses its
	// values. A failed run keeps them, so a retry continues reading where
	// it stopped once it claims each token again. A run with purge set
	// loses its data when it completes or fails, its entries lose their
	// outputs and errors, and it loses its values even when it failed,
	// since it can't be retried. release returns LeaseLostError, and saves
	// nothing, when the run isn't running or lease is no longer active.
	release(ctx context.Context, id RunID, lease Lease, outcome Outcome, now time.Time) !
	// find returns the run with the ID, with found false when no run has
	// it.
	find(ctx context.Context, id RunID) !Found
	// entries returns the run's entries, in the order the run first
	// reached them.
	entries(ctx context.Context, id RunID) ![]Entry
	// list returns the runs that filter selects, newest first.
	list(ctx context.Context, filter Filter) ![]RunRecord
	// cancel marks an unfinished run cancelled with the reason, finished at
	// now, as RunRecord.cancel applies it, and gives up its unique key. The
	// run gives up its tokens and loses its values, and loses its data when
	// purge is set. It reports false when the run doesn't exist or has
	// ended.
	cancel(ctx context.Context, id RunID, reason string, now time.Time) !bool
	// retry marks a failed run pending again, due at now, without its
	// error and without its failed entries. It reports false when the run
	// hasn't failed or has lost its data.
	retry(ctx context.Context, id RunID, now time.Time) !bool
	// overdue returns the runs that should have advanced by now and
	// haven't: pending and waiting runs whose wake_at has passed, waiting
	// runs whose wait a resume has answered, and running runs whose lease
	// has run out.
	overdue(ctx context.Context, now time.Time) ![]RunRecord
	// prune deletes the runs that finished before before, with their
	// entries and values, and returns how many runs it deleted.
	prune(ctx context.Context, before time.Time) !i64
}

// Received is what Store.wait found: the value numbered as asked, when
// it has arrived.
pub struct Received {
pub:
	value string
	ok    bool
}

// Resumed is what Store.resume did: the token's owner, or '' when no
// unfinished run owns it, and whether the owner should advance.
pub struct Resumed {
pub:
	owner RunID
	due   bool
}

// Waiter is the run that Store.waiting found waiting for a token.
pub struct Waiter {
pub:
	id    RunID
	found bool
}

// Found is the run that Store.find found.
pub struct Found {
pub:
	run   RunRecord
	found bool
}

// TokenOwnedError reports that a run can't claim a token, because another
// unfinished run owns it. Store.create and Store.wait return it, and start
// returns it wrapped when a token passed to claim_token is taken.
//
// The Go port wraps the store's error in start's; here start returns the
// store's error with workflow set, which its message then names.
pub struct TokenOwnedError {
	Error
pub:
	token string
	owner RunID
	// workflow is the workflow whose start claimed the token, when start
	// returns the error.
	workflow string
}

pub fn (e TokenOwnedError) msg() string {
	owned := 'the unfinished run ${e.owner} owns the token `${e.token}`'
	if e.workflow != '' {
		return "workflow: the workflow ${e.workflow} can't claim the token `${e.token}`, which the unfinished run ${e.owner} owns: ${owned}"
	}
	return owned
}

// NewRun holds the initial fields of a workflow run passed to
// Store.create.
pub struct NewRun {
pub:
	// id is the run's unique identifier.
	id RunID
	// workflow is the workflow's registered name.
	workflow string
	// input holds the JSON-encoded workflow struct.
	input string
	// context holds the JSON-encoded context values captured at start and
	// restored on every advance.
	context string
	// connection is the queue connection for the run's advance jobs.
	connection string
	// queue is the queue name for the run's advance jobs.
	queue string
	// created_at is when the run started.
	created_at time.Time
	// wake_at is when the run is eligible for its first advance.
	wake_at time.Time
	// attributes holds the initial labels set on the run.
	attributes map[string]string
	// unique is an optional deduplication key held until the run ends.
	unique string
	// purge deletes payload data when the run finishes.
	purge bool
	// tokens are the tokens the run owns from its start, set with
	// claim_token, so the values resumed before the run waits for them are
	// kept for it.
	tokens []string
}

// RunRecord holds a persisted workflow run without its journal entries.
pub struct RunRecord {
pub mut:
	// id is the run's unique identifier.
	id RunID
	// workflow is the workflow's registered name.
	workflow string
	// input holds the JSON-encoded workflow struct, or purged_input once
	// purged.
	input string
	// context holds the JSON-encoded context values restored on each
	// advance.
	context string
	// connection is the queue connection for the run's advance jobs.
	connection string
	// queue is the queue name for the run's advance jobs.
	queue string
	// status is the run's current Status.
	status Status
	// output holds the workflow's JSON-encoded return value once
	// completed, or empty.
	output string
	// error holds the failure message once failed or the cancellation
	// reason once cancelled, or empty.
	error string
	// wake_at is the next scheduled wake-up time, or the zero time if the
	// run waits only for a resume or has ended.
	wake_at time.Time
	// created_at is when the run started.
	created_at time.Time
	// finished_at is when the run reached a terminal status, or the zero
	// time.
	finished_at time.Time
	// attributes holds the run's labels.
	attributes map[string]string
	// purge deletes the run's input, context, output, error, and entry
	// payloads once the run finishes.
	purge bool
}

// purged_input is the placeholder JSON stored in RunRecord.input after a
// run's data has been purged.
pub const purged_input = 'null'

// purged_context is what a purged run's context reads as.
const purged_context = '{}'

// new_record initializes a pending RunRecord from run for Store.create.
pub fn new_record(run NewRun) RunRecord {
	return RunRecord{
		id:         run.id
		workflow:   run.workflow
		input:      run.input
		context:    run.context
		connection: run.connection
		queue:      run.queue
		status:     .pending
		wake_at:    run.wake_at
		created_at: run.created_at
		attributes: run.attributes.clone()
		purge:      run.purge
	}
}

// end applies outcome at time now for Store.release. If r.purge is true
// and outcome ends the run, end clears the run's payload data.
pub fn (mut r RunRecord) end(outcome Outcome, now time.Time) {
	match outcome.status {
		.completed {
			r.status = .completed
			r.output = outcome.output
			r.wake_at = time.Time{}
			r.finished_at = now
		}
		.failed {
			r.status = .failed
			r.error = outcome.error
			r.wake_at = time.Time{}
			r.finished_at = now
		}
		else {
			r.status = .waiting
			r.wake_at = outcome.wake_at
		}
	}
	if r.purge && r.status.ended() {
		r.forget_data()
	}
}

// cancel marks r as cancelled at time now with reason for Store.cancel.
// If r.purge is true, cancel clears payload data while keeping reason in
// error.
pub fn (mut r RunRecord) cancel(reason string, now time.Time) {
	r.status = .cancelled
	r.wake_at = time.Time{}
	r.finished_at = now
	if r.purge {
		r.forget_data()
	}
	r.error = reason
}

fn (mut r RunRecord) forget_data() {
	r.input = purged_input
	r.context = purged_context
	r.output = ''
	r.error = ''
}

// Kind identifies the type of operation recorded in a journal Entry.
pub enum Kind {
	// step records a step from step, do or a task.
	step
	// sleep records a sleep from Run.sleep or Run.sleep_until.
	sleep
	// wait records a token wait from wait_for or wait_within.
	wait
	// inbox records a single read of an Inbox, named "<token> #<read>"
	// such as "expenses.7.votes #2".
	inbox
}

// Entry represents a single line in a run's journal: a step, sleep, wait,
// or inbox read, uniquely identified within the run by kind and name.
pub struct Entry {
pub mut:
	// kind identifies the entry type.
	kind Kind
	// name is the step or sleep name, the wait token, or the inbox token
	// and read number.
	name string
	// status is pending, completed, or failed.
	status Status
	// tries is the number of attempts made for a step entry.
	tries int
	// output holds the JSON-encoded step return value or resume payload, or
	// empty for a timed-out wait or incomplete entry.
	output string
	// error holds the error message from the step's last failed attempt.
	error string
	// wake_at is when the sleep ends, the wait times out, or the next retry
	// is scheduled, or the zero time.
	wake_at time.Time
	// started_at is when the run first reached this entry.
	started_at time.Time
	// finished_at is when the entry completed or failed, or the zero time.
	finished_at time.Time
}

// LeaseLostError is returned by fenced Store write methods (record, wait,
// stop_waiting, set_attributes, renew and release) when the run is no
// longer running or the caller's Lease token no longer matches the active
// lease.
pub struct LeaseLostError {
	Error
}

pub fn (e LeaseLostError) msg() string {
	return 'workflow: advance lost its lease'
}

// lease_lost is the error a store returns for a lost lease.
pub fn lease_lost() IError {
	return LeaseLostError{}
}

// Lease identifies one advance's lease on a workflow run.
//
// Store.claim returns a distinct non-empty Lease per claim, and every
// in-advance Store write carries it back so a stalled advance whose lease
// expired cannot overwrite a newer advance's work.
pub type Lease = string

// new_lease generates a unique time-ordered UUIDv7 fencing token for a new
// lease.
pub fn new_lease() Lease {
	return Lease(str.uuid7())
}

// ClaimState reports the outcome of a Store.claim attempt.
pub enum ClaimState {
	// claimed indicates that the caller acquired the lease and the run is
	// now running.
	claimed = 1
	// held indicates that another worker currently holds the run's lease.
	held
	// ended indicates that the run does not exist or has already ended.
	ended
}

// Claim is the result of Store.claim.
pub struct Claim {
pub:
	// state reports whether the claim succeeded.
	state ClaimState
	// run holds the run's record when state is claimed.
	run RunRecord
	// entries holds the run's journal when state is claimed.
	entries []Entry
	// lease is the fencing token for this claim when state is claimed.
	lease Lease
}

// Outcome is how an advance ended, which Store.release saves.
pub struct Outcome {
pub:
	// status is completed, failed, or waiting.
	status Status
	// wake_at is when a waiting run wakes, or the zero time when it waits
	// only for a resume.
	wake_at time.Time
	// output is a completed run's JSON-encoded return value.
	output string
	// error is a failed run's error message.
	error string
}

// Filter selects the runs that Store.list returns.
pub struct Filter {
pub:
	// status keeps only runs with this status, or all when unset.
	status ?Status
	// workflow keeps only runs of this workflow name, or all when empty.
	workflow string
	// attributes keeps only runs that have each of these labels.
	attributes map[string]string
	// limit caps how many runs list returns, or 0 for no cap.
	limit int
}

// matches reports whether run passes the filter's status, workflow and
// attributes. A store that filters in memory may use it.
pub fn (f Filter) matches(run RunRecord) bool {
	if status := f.status {
		if run.status != status {
			return false
		}
	}
	if f.workflow != '' && run.workflow != f.workflow {
		return false
	}
	for name, value in f.attributes {
		got := run.attributes[name] or { return false }
		if got != value {
			return false
		}
	}
	return true
}
