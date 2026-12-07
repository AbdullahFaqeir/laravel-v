module db

import context
import sync
import time
import laravel.log

// Work is a function waiting for a commit.
struct Work {
	ctx context.Context
	run fn (ctx context.Context) ! = unsafe { nil }
}

enum FrameState {
	pending
	released
	committed
	rolled_back
}

// Frame is a transaction's or a savepoint's work waiting for the commit.
// A savepoint's frame hands its work to its parent when it's released.
@[heap]
struct Frame {
mut:
	parent &Frame = unsafe { nil }
	mu     &sync.Mutex = sync.new_mutex()
	state  FrameState
	work   []Work
	// writes is the session watcher of a write made in the transaction,
	// published when it commits.
	writes &SessionWrites = unsafe { nil }
}

fn (mut f Frame) note_writes(w &SessionWrites) {
	f.mu.lock()
	f.writes = w
	f.mu.unlock()
}

// publish_writes passes a savepoint's write to its parent before the
// parent resumes. Only the outermost commit publishes it to the request.
fn (mut f Frame) publish_writes() {
	f.mu.lock()
	w := f.writes
	f.mu.unlock()
	if w == unsafe { nil } {
		return
	}
	if f.parent != unsafe { nil } {
		f.parent.note_writes(w)
	} else {
		w.mark()
	}
}

// hold keeps work until the commit. It reports whether the work should
// run now, because the transaction has committed.
fn (mut f Frame) hold(w Work) !bool {
	f.mu.lock()
	match f.state {
		.pending {
			f.work << w
			f.mu.unlock()
			return false
		}
		.released {
			f.mu.unlock()
			if f.parent == unsafe { nil } {
				return true
			}
			return f.parent.hold(w)
		}
		.committed {
			f.mu.unlock()
			return true
		}
		.rolled_back {
			f.mu.unlock()
			return error("db: after_commit needs a transaction that hasn't rolled back")
		}
	}
}

// commit ends the frame's transaction or savepoint. The outermost one
// runs its work, and a savepoint hands it to its parent. It returns the
// first failure of work it ran; the work after it doesn't run.
fn (mut f Frame) commit() ?IError {
	f.mu.lock()
	held := f.work.clone()
	f.work = []Work{}
	f.state = if f.parent == unsafe { nil } { FrameState.committed } else { FrameState.released }
	f.mu.unlock()
	for w in held {
		mut now := true
		if f.parent != unsafe { nil } {
			now = f.parent.hold(w) or { return err }
		}
		if now {
			w.run(w.ctx) or { return err }
		}
	}
	return none
}

// roll_back discards the frame's work, unless it has already ended.
fn (mut f Frame) roll_back() {
	f.mu.lock()
	if f.state == .pending {
		f.state = .rolled_back
		f.work = []Work{}
	}
	f.mu.unlock()
}

// Core is a transaction's connection, which its savepoints share.
@[heap]
struct Core {
mut:
	conn Conn
	pool &Pool = unsafe { nil }
	// mu makes the statements of a transaction take turns, since one
	// connection runs one at a time.
	mu     &sync.Mutex = sync.new_mutex()
	broken bool
	// restore holds statements to run on the connection when the
	// transaction ends, before the pool gets it back.
	restore []string
	// committed makes work for after the commit run as soon as the
	// outermost transaction of the code under test ends, and keeps
	// db.outside inside: a test's transaction is never committed.
	committed bool
	// guarded sets a savepoint before each statement, so a statement that
	// fails doesn't end a transaction that is never committed (PostgreSQL
	// refuses every statement after a failed one).
	guarded bool
}

// Transaction is a transaction that you commit or roll back yourself, or
// a savepoint inside one. db.transaction does both for you, and is the
// right choice for most code.
@[heap]
pub struct Transaction {
mut:
	core   &Core        = unsafe { nil }
	parent &Transaction = unsafe { nil }
	frame  &Frame       = unsafe { nil }
	name   string // the connection's name
	base   context.Context
	depth  int
	ended  bool
	// level is the transaction's or savepoint's hold on the connection,
	// and parent_hold the parent's level that a savepoint holds while it
	// is open.
	level       &Level = unsafe { nil }
	parent_hold &Hold  = unsafe { nil }
	// statements are the statements prepared in it, which end with it.
	statements []&PreparedStatement
}

// Outside marks a context whose queries leave the transaction.
struct Outside {}

fn tx_key(name string) string {
	return 'laravel.db.tx.' + name
}

const transaction_ended = 'db: the transaction has ended; a query that outlives it needs db.outside(ctx)'

// tx_from returns the transaction a context is in, on a connection. The
// caller checks whether it has ended: its connection is gone by then.
fn tx_from(ctx context.Context, name string) ?&Transaction {
	v := ctx.value(tx_key(name)) or { return none }
	if v is &Transaction {
		// Under a test's transaction, work that outlived a savepoint, such
		// as work held for its commit, runs in the transaction around it.
		found := v as &Transaction
		mut tx := unsafe { found }
		for tx.ended && tx.core.committed && tx.parent != unsafe { nil } {
			tx = tx.parent
		}
		return tx
	}
	return none
}

fn begin_statement(dialect Dialect) string {
	return match dialect {
		// "immediate" takes the write lock up front, so two transactions
		// can't deadlock when both turn from reading to writing.
		.sqlite { 'begin immediate' }
		.mysql, .mariadb { 'start transaction' }
		.postgres { 'begin' }
	}
}

// statement runs one of the transaction's own statements. A canceled
// context fails it, as it fails a query.
fn (mut c Core) statement(ctx context.Context, stmt string) ! {
	if err := canceled(ctx) {
		return err
	}
	start := time.now()
	c.mu.lock()
	c.conn.exec(stmt, []Value{}) or {
		c.note(err)
		c.mu.unlock()
		c.pool.finish(ctx, stmt, start, err)
		return wrap(err, stmt)
	}
	c.mu.unlock()
	c.pool.listen(ctx, stmt, start)
}

// note remembers a connection that broke, so the pool doesn't keep it.
fn (mut c Core) note(err IError) {
	if err is DriverError {
		if err.failure == .lost_connection {
			c.broken = true
		}
	}
}

// guard sets the savepoint that a statement of a guarded transaction can
// fail back to. When the statement before failed, the savepoint can't be
// set, and rolling back to the last one undoes the failure.
fn (mut c Core) guard() {
	if _ := c.conn.exec('savepoint laravel_statement', []Value{}) {
		return
	}
	c.conn.exec('rollback to savepoint laravel_statement', []Value{}) or { return }
}

// give_back returns the connection to the pool when the outermost
// transaction ends.
fn (mut c Core) give_back() {
	for stmt in c.restore {
		c.conn.exec(stmt, []Value{}) or {
			// The pool mustn't hand out a connection left as it is.
			c.broken = true
			break
		}
	}
	if c.broken {
		c.pool.discard(mut c.conn)
	} else {
		c.pool.release(c.conn)
	}
}

fn (t &Transaction) savepoint() string {
	return 'laravel_${t.depth}'
}

// begin starts a transaction that you end yourself with commit or
// rollback. With a context that is already in a transaction, it makes a
// savepoint. Rolling back a committed transaction does nothing, so defer
// the rollback right after begin, and any early return rolls back:
//
//	mut tx := db.begin(ctx)!
//	defer {
//		tx.rollback() or {}
//	}
//	db.exec(tx.context(), 'insert into notes (body) values (?)', 'Keep this')!
//	tx.commit()!
pub fn begin(ctx context.Context) !&Transaction {
	d := from(ctx)!
	name := connection_name(ctx, d)
	if mut outer := tx_from(ctx, name) {
		// The savepoint's context is the one given here, with whatever
		// it has gained since the transaction began.
		return outer.begin_from(ctx)
	}
	mut pool := d.pool(name)!
	// A transaction runs on the writer, and counts as a write.
	pool.wrote(ctx)
	mut conn := pool.acquire()!
	return begin_on(ctx, name, mut pool, mut conn, []string{})
}

// begin_on starts a transaction on a connection borrowed from the pool,
// which gets it back when the transaction ends, after the restore
// statements have run on it.
fn begin_on(ctx context.Context, name string, mut pool Pool, mut conn Conn, restore []string) !&Transaction {
	mut core := &Core{
		conn:    conn
		pool:    pool
		restore: restore
		guarded: pool.guard_statements
	}
	stmt := begin_statement(pool.dialect)
	start := time.now()
	conn.exec(stmt, []Value{}) or {
		core.note(err)
		core.give_back()
		return wrap(err, stmt)
	}
	pool.listen(ctx, 'begin', start)
	return &Transaction{
		core:  core
		frame: &Frame{}
		name:  name
		base:  ctx
		depth: 1
		level: new_level()
	}
}

// begin makes a savepoint inside the transaction.
pub fn (mut t Transaction) begin() !&Transaction {
	return t.begin_from(t.base)
}

fn (mut t Transaction) begin_from(ctx context.Context) !&Transaction {
	if t.ended {
		return error(transaction_ended)
	}
	// The savepoint holds this level while it's open, so this level's
	// other work waits rather than run inside the savepoint.
	mut parent_hold := t.level.take(ctx, .savepoint)!
	if t.ended {
		parent_hold.release()
		return error(transaction_ended)
	}
	mut child := &Transaction{
		core:        t.core
		parent:      t
		name:        t.name
		base:        ctx
		depth:       t.depth + 1
		level:       new_level()
		parent_hold: parent_hold
	}
	// The savepoint of a test's transaction is the outermost transaction
	// of the code under test, so it has no frame to hand its work to.
	child.frame = &Frame{
		parent: t.frame
	}
	if t.core.guarded && t.depth == 1 {
		// The savepoint's statements don't guard this level, so a failed
		// statement on this level ends its aborted state here.
		t.core.mu.lock()
		t.core.guard()
		t.core.mu.unlock()
	}
	mut hold := child.level.take(ctx, .statement) or {
		parent_hold.release()
		return err
	}
	t.core.statement(ctx, 'savepoint ${child.savepoint()}') or {
		hold.release()
		parent_hold.release()
		return err
	}
	hold.release()
	return child
}

// end ends the transaction or savepoint, and lets a savepoint's parent run
// its other work again.
fn (mut t Transaction) end() {
	t.ended = true
	t.close_statements()
	if t.parent_hold != unsafe { nil } {
		t.parent_hold.release()
	}
}

// as_committed makes the transaction the database that code under test
// sees, for a test harness that never commits it. The transactions of the
// code under test are savepoints in it, and count as committed once they
// are released: work held with db.after_commit runs then, and db.outside
// stays inside. On PostgreSQL, a statement that fails doesn't end the
// transaction.
pub fn (mut t Transaction) as_committed() {
	t.core.committed = true
	t.core.guarded = t.core.pool.dialect == .postgres
	t.frame = unsafe { nil }
}

// context returns a copy of the context the transaction began with whose
// queries run in the transaction.
pub fn (t &Transaction) context() context.Context {
	return context.with_value(t.base, tx_key(t.name), context.Any(t))
}

// commit commits the transaction, or releases the savepoint, and runs the
// work held for after the commit. When that work fails, the data is
// already committed: commit reports the failure and returns normally.
pub fn (mut t Transaction) commit() ! {
	if t.ended {
		return error(transaction_ended)
	}
	mut hold := t.level.take(t.base, .statement)!
	if t.ended {
		hold.release()
		return error(transaction_ended)
	}
	if t.depth > 1 {
		t.core.statement(t.base, 'release savepoint ${t.savepoint()}') or {
			failed := err
			hold.release()
			t.rollback() or {}
			return failed
		}
		hold.release()
		t.end()
	} else {
		if t.core.guarded {
			t.core.mu.lock()
			t.core.guard()
			t.core.mu.unlock()
		}
		t.end()
		t.core.statement(t.base, 'commit') or {
			failed := err
			t.core.statement(uncanceled(t.base), 'rollback') or { t.core.broken = true }
			hold.release()
			t.discard_held()
			t.core.give_back()
			return failed
		}
		hold.release()
		t.core.give_back()
	}
	if t.frame != unsafe { nil } {
		t.frame.publish_writes()
		if failed := t.frame.commit() {
			report_after_commit(t.base, failed)
		}
	}
}

// rollback rolls the transaction back, or rolls back to the savepoint.
// After a commit or a rollback, it does nothing. A savepoint rolls back
// even when the context of its work was canceled, so the transaction
// around it stays usable.
pub fn (mut t Transaction) rollback() ! {
	if t.ended {
		return
	}
	t.discard_held()
	ctx := uncanceled(t.base)
	if t.depth > 1 {
		// The savepoint waits for work of its own that another thread
		// still runs.
		mut hold := t.level.take(ctx, .statement) or {
			t.end()
			return err
		}
		t.core.statement(ctx, 'rollback to savepoint ${t.savepoint()}') or {
			hold.release()
			t.end()
			return err
		}
		t.core.statement(ctx, 'release savepoint ${t.savepoint()}') or {}
		hold.release()
		t.end()
		return
	}
	t.end()
	t.core.statement(ctx, 'rollback') or {
		// A connection that couldn't roll back may still be in the
		// transaction, so the pool mustn't hand it out again.
		t.core.broken = true
		t.core.give_back()
		return err
	}
	t.core.give_back()
}

// discard_held drops the work held for after the commit.
fn (mut t Transaction) discard_held() {
	if t.frame != unsafe { nil } {
		t.frame.roll_back()
	}
}

// report_after_commit reports work that failed after its commit to the
// log of the application ctx carries, as web.report reports an error.
fn report_after_commit(ctx context.Context, err IError) {
	// The report keeps the error's code, so that it is a fault only when
	// the error is.
	log.report(ctx, log.from(ctx).in_package('laravel/db'), error_with_code('db: work held for after the commit failed, and the work after it did not run: ${err.msg()}',
		err.code()), log.attr('type', err.type_name()))
}

// transaction runs work inside a database transaction. It commits when
// work returns, and rolls back when work fails or panics. work receives a
// context that is in the transaction, and every query run with it joins.
// The error work returns comes back as it is.
//
// Called with a context that is already in a transaction, it makes a
// savepoint: when the inner work fails, only its writes roll back.
pub fn transaction(ctx context.Context, work fn (ctx context.Context) !) ! {
	mut tx := begin(ctx)!
	return tx.complete(work)
}

// complete runs work in the transaction, then commits it, or rolls it
// back when work fails or panics.
fn (mut t Transaction) complete(work fn (ctx context.Context) !) ! {
	defer {
		// A panic in work unwinds through here.
		t.rollback() or {}
	}
	work(t.context()) or {
		failed := err
		t.rollback() or { return error('${failed.msg()}; and the rollback failed: ${err.msg()}') }
		return failed
	}
	t.commit()!
}

// transaction_value runs work in a transaction like db.transaction, and
// returns the value work returns when the transaction commits.
//
//	order := db.transaction_value[Order](r, fn [form] (ctx context.Context) !Order {
//		return create_order(ctx, form)
//	})!
pub fn transaction_value[T](ctx context.Context, work fn (ctx context.Context) !T) !T {
	mut tx := begin(ctx)!
	defer {
		tx.rollback() or {}
	}
	value := work(tx.context()) or {
		failed := err
		tx.rollback() or { return error('${failed.msg()}; and the rollback failed: ${err.msg()}') }
		return failed
	}
	tx.commit()!
	return value
}

// transaction_with_attempts runs work in a transaction like
// db.transaction, and runs it again when the database reports a deadlock
// or a lock wait that timed out, up to attempts times in all. Other errors
// don't retry. Keep what can't run twice, such as sending an email, out of
// work, or hold it until the commit with db.after_commit.
//
// Inside a transaction, work runs once as a savepoint: MySQL rolls back
// the whole transaction on a deadlock, so the outermost one must retry.
pub fn transaction_with_attempts(ctx context.Context, attempts int, work fn (ctx context.Context) !) ! {
	mut tries := if attempts < 1 { 1 } else { attempts }
	if in_transaction(ctx) {
		tries = 1
	}
	for attempt in 1 .. tries + 1 {
		transaction(ctx, work) or {
			if attempt < tries && retries_after(ctx, err) {
				continue
			}
			return err
		}
		return
	}
}

// retries_after reports whether a transaction that failed with err runs
// again: after a deadlock or a lock wait that timed out, while its
// context goes on.
fn retries_after(ctx context.Context, err IError) bool {
	mut c := ctx
	return failure_of(err) in [.deadlock, .lock_timeout] && c.err() is none
}

// transaction_value_with_attempts runs work in a transaction like
// db.transaction_value, and runs it again after a deadlock or a lock wait
// that timed out, as db.transaction_with_attempts does.
pub fn transaction_value_with_attempts[T](ctx context.Context, attempts int, work fn (ctx context.Context) !T) !T {
	mut tries := if attempts < 1 { 1 } else { attempts }
	if in_transaction(ctx) {
		tries = 1
	}
	for _ in 1 .. tries {
		value := transaction_value[T](ctx, work) or {
			if retries_after(ctx, err) {
				continue
			}
			return err
		}
		return value
	}
	return transaction_value[T](ctx, work)
}

// in_transaction reports whether a context's queries run in a transaction.
pub fn in_transaction(ctx context.Context) bool {
	d := from(ctx) or { return false }
	tx := tx_from(ctx, connection_name(ctx, d)) or { return false }
	return !tx.ended
}

// after_commit holds work until the outermost transaction the context is
// in commits, and discards it if the transaction, or the savepoint it was
// held in, rolls back: for sending an email or queueing a job about rows
// that must exist first. Outside a transaction, the work runs at once, and
// its error comes back. The work receives a context outside the
// transaction, which has ended by then.
pub fn after_commit(ctx context.Context, work fn (ctx context.Context) !) ! {
	detached := outside(ctx)
	d := from(ctx) or { return work(detached) }
	mut tx := tx_from(ctx, connection_name(ctx, d)) or { return work(detached) }
	if tx.frame == unsafe { nil } {
		// A transaction without a frame, as a test's, runs the work at once.
		return work(detached)
	}
	now := tx.frame.hold(Work{
		ctx: detached
		run: work
	})!
	if now {
		work(detached)!
	}
}

// outside returns a copy of the context whose queries run outside the
// transaction, for a write that must survive a rollback. On SQLite, which
// lets one transaction write at a time, make such a write before the
// transaction begins or after it ends: in memory there is only one
// connection, and a file's write lock is taken.
pub fn outside(ctx context.Context) context.Context {
	d := from(ctx) or { return ctx }
	name := connection_name(ctx, d)
	if tx := tx_from(ctx, name) {
		if tx.core.committed {
			// A test's transaction is the database the test sees, so the
			// work stays where it is: a query on the test's transaction
			// would run inside the open savepoint anyway, and would wait
			// for it.
			return ctx
		}
	}
	return context.with_value(ctx, tx_key(name), context.Any(Outside{}))
}

