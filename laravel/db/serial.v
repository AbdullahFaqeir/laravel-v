module db

import context
import sync
import time

// A Level is a transaction's or a savepoint's hold on the transaction's
// connection, which runs one statement at a time and has one result open
// at a time. A statement holds its level until its rows are read. A cursor
// holds it until it is closed, and a savepoint holds its parent's level
// until the savepoint ends, so the parent's other work can't run inside
// the savepoint. Ported from the Go port's serial.go.
@[heap]
struct Level {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	held   bool
	kind   HoldKind
	branch voidptr
	// freed closes when the holder lets go.
	freed chan bool = chan bool{}
}

enum HoldKind {
	statement
	cursor
	savepoint
}

// Hold is a level that work holds; release lets it go, once.
@[heap]
struct Hold {
mut:
	level    &Level = unsafe { nil }
	released bool
}

fn (mut h Hold) release() {
	if h.released || h.level == unsafe { nil } {
		return
	}
	h.released = true
	h.level.release()
}

fn new_level() &Level {
	return &Level{}
}

// error_savepoint_open is what a query fails with when it runs on an
// outer transaction while a savepoint of the same work is open.
pub const error_savepoint_open = "db: a nested transaction on this transaction is still open, and a query would run inside it: run queries inside db.transaction with the ctx its function receives, and give threads of your own db.concurrent(ctx)"

// error_cursor_open is what a query fails with when it runs on a
// transaction while a cursor of the same work is open.
pub const error_cursor_open = 'db: a cursor holds the transaction\'s connection until it is closed: read the rows with select or get first when the loop needs to run queries'

// take waits for the level and holds it as kind. A cursor or a savepoint
// that the context's own work holds fails instead, since that work would
// wait for itself.
fn (mut l Level) take(ctx context.Context, kind HoldKind) !&Hold {
	b := branch_of(ctx)
	for {
		l.mu.lock()
		if !l.held {
			l.held = true
			l.kind = kind
			l.branch = b
			l.mu.unlock()
			return &Hold{
				level: l
			}
		}
		holder_kind, holder_branch, freed := l.kind, l.branch, l.freed
		l.mu.unlock()
		if holder_kind != .statement && holder_branch == b {
			if holder_kind == .cursor {
				return error(error_cursor_open)
			}
			return error(error_savepoint_open)
		}
		mut c := ctx
		done := c.done()
		select {
			_ := <-freed {}
			_ := <-done {
				return c.err()
			}
		}
	}
	return error('db: unreachable')
}

fn (mut l Level) release() {
	l.mu.lock()
	l.held = false
	l.branch = unsafe { nil }
	l.freed.close()
	l.freed = chan bool{}
	l.mu.unlock()
}

// Branch is a piece of work that runs at the same time as other work in a
// transaction.
@[heap]
struct Branch {
	id u8
}

const branch_key = 'laravel.db.branch'

fn branch_of(ctx context.Context) voidptr {
	v := ctx.value(branch_key) or { return unsafe { nil } }
	if v is &Branch {
		return voidptr(v)
	}
	return unsafe { nil }
}

// concurrent returns a copy of ctx for a thread that runs at the same time
// as other work in the same transaction:
//
//	spawn fn [ctx, id] () {
//		orders.ship(db.concurrent(ctx), id) or {}
//	}()
//
// A transaction runs one statement at a time, so the queries of a
// concurrent context wait their turn behind the other threads', while a
// query of the same work that would wait for its own open savepoint or
// cursor fails with error_savepoint_open or error_cursor_open. Outside a
// transaction, queries already run at the same time on the pool's
// connections.
pub fn concurrent(ctx context.Context) context.Context {
	return context.with_value(ctx, branch_key, context.Any(&Branch{}))
}

// canceled returns the error of a context that was canceled or whose
// deadline passed, or none.
fn canceled(ctx context.Context) ?IError {
	mut c := ctx
	err := c.err()
	if err is none {
		return none
	}
	return err
}

// Uncanceled is a context with another's values that is never canceled,
// as Go's context.WithoutCancel: a savepoint rolls back even after the
// context of its work was canceled, so the transaction around it stays
// usable.
struct Uncanceled {
	parent context.Context
mut:
	never chan int = chan int{}
}

// without_cancel returns a copy of ctx, with its values, that is never
// canceled, as Go's context.WithoutCancel: for work that must finish
// after the work that started it was canceled.
pub fn without_cancel(ctx context.Context) context.Context {
	return uncanceled(ctx)
}

fn uncanceled(ctx context.Context) context.Context {
	return &Uncanceled{
		parent: ctx
	}
}

pub fn (u &Uncanceled) deadline() ?time.Time {
	return none
}

pub fn (u &Uncanceled) value(key context.Key) ?context.Any {
	return u.parent.value(key)
}

pub fn (mut u Uncanceled) done() chan int {
	return u.never
}

pub fn (u &Uncanceled) err() IError {
	return none
}

pub fn (u &Uncanceled) str() string {
	return 'db.uncanceled'
}

// is_canceled reports whether an error is a context's cancellation or
// passed deadline.
pub fn is_canceled(err IError) bool {
	return err.msg() in ['context canceled', 'context deadline exceeded']
}
