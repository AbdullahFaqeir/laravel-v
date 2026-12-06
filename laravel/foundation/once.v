module foundation

import context
import sync

// Unit is what one unit of work remembers for laravel.once and
// laravel.once_for, by key: a request, a job's try, a command, a scheduled
// task, or a test client's context. Laravel gives each one a unit of its
// own with with_unit.
@[heap]
pub struct Unit {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	values map[string]&Memo
	// waits counts, for each value being computed, the waits of its calls
	// for other values, so a wait that would close a cycle panics in place
	// of waiting forever.
	waits map[string]map[string]int
}

// Memo is one remembered value. done closes once value and err are set,
// or once forgotten is, when the call that computed them stopped without a
// result to keep.
@[heap]
struct Memo {
	key string
mut:
	done      chan bool = chan bool{}
	value     voidptr
	err       ?IError
	forgotten bool
}

// Computing is a value being computed, and the value whose computation
// called it.
@[heap]
struct Computing {
	memo   &Memo
	parent ?&Computing
}

const unit_key = 'laravel.foundation.unit'
const computing_key = 'laravel.foundation.computing'

// with_unit returns a copy of ctx with a unit of work of its own.
pub fn with_unit(ctx context.Context) context.Context {
	return context.with_value(ctx, unit_key, context.Any(&Unit{}))
}

fn unit_of(ctx context.Context) ?&Unit {
	if v := ctx.value(unit_key) {
		if v is &Unit {
			return v
		}
	}
	return none
}

fn computing_of(ctx context.Context) ?&Computing {
	if v := ctx.value(computing_key) {
		if v is &Computing {
			return v
		}
	}
	return none
}

// Remembered is what once returned: the value compute made, behind a
// pointer, or its error.
pub struct Remembered {
pub:
	value voidptr
	err   ?IError
}

// once returns what compute returns for key, calling compute only for the
// first call in ctx's unit of work, as the Go port's scope.Once. Calls at
// the same time wait for the first, and a waiter whose ctx ends returns
// its error without stopping the first. A compute that panics, or that
// fails because its own ctx ended, is forgotten, so the next call computes
// the value again. compute receives ctx with key marked as computing, so it
// passes that ctx on. once panics, naming function, when ctx carries no
// unit of work, and when computing key needs key's own value, directly or
// through values other threads compute, which would wait forever.
pub fn once(ctx context.Context, function string, key string, compute fn (ctx context.Context) !voidptr) Remembered {
	mut u := unit_of(ctx) or {
		panic('${function} needs the context of a unit of work, such as a request, a job, a command or a test client\'s context')
	}
	chain := computing_of(ctx)
	for {
		u.mu.lock()
		mut m := &Memo(unsafe { nil })
		mut found := false
		if existing := u.values[key] {
			m = existing
			found = true
			if !is_done(m) && u.cycles(m, chain) {
				u.mu.unlock()
				panic('${function}: the function calls itself with the same key while it computes the value, directly or through another value it needs, so it would wait for itself forever; compute the inner value with another function or key')
			}
			u.count(chain, m, 1)
		} else {
			m = &Memo{
				key: key
			}
			u.values[key] = m
		}
		u.mu.unlock()

		if !found {
			u.compute(context.with_value(ctx, computing_key, context.Any(&Computing{
				memo:   m
				parent: chain
			})), key, mut m, compute)
			return Remembered{
				value: m.value
				err:   m.err
			}
		}

		mut c := ctx
		ctx_done := c.done()
		mut ended := false
		select {
			_ := <-m.done {}
			_ := <-ctx_done {
				ended = true
			}
		}
		u.mu.lock()
		u.count(chain, m, -1)
		forgotten := m.forgotten
		u.mu.unlock()
		if ended {
			return Remembered{
				err: c.err()
			}
		}
		if !forgotten {
			return Remembered{
				value: m.value
				err:   m.err
			}
		}
	}
	return Remembered{}
}

fn is_done(m &Memo) bool {
	mut done := m.done
	return done.closed
}

// cycles reports whether waiting for m from a call that computes chain's
// values would wait forever: m is one of them, or m's computation waits,
// through other values, for one of them. u.mu is held.
fn (u &Unit) cycles(m &Memo, chain ?&Computing) bool {
	mut c := chain
	for {
		link := c or { break }
		if link.memo.key == m.key {
			return true
		}
		c = link.parent
	}
	waits := (u.waits[m.key] or { return false }).clone()
	for waited, _ in waits {
		if other := u.values[waited] {
			if u.cycles(other, chain) {
				return true
			}
		}
	}
	return false
}

// count adds delta to the waits for m of each value that chain computes,
// since each of them waits for m too. u.mu is held.
fn (mut u Unit) count(chain ?&Computing, m &Memo, delta int) {
	mut c := chain
	for {
		link := c or { break }
		mut waits := (u.waits[link.memo.key] or { map[string]int{} }).clone()
		waits[m.key] = (waits[m.key] or { 0 }) + delta
		if waits[m.key] or { 0 } == 0 {
			waits.delete(m.key)
		}
		if waits.len == 0 {
			u.waits.delete(link.memo.key)
		} else {
			u.waits[link.memo.key] = waits.clone()
		}
		c = link.parent
	}
}

fn (mut u Unit) compute(ctx context.Context, key string, mut m Memo, compute fn (ctx context.Context) !voidptr) {
	mut finished := false
	defer {
		mut c := ctx
		stopped := c.err() !is none && is_context_error(m.err)
		if !finished || stopped {
			u.mu.lock()
			u.values.delete(key)
			m.forgotten = true
			u.mu.unlock()
		}
		m.done.close()
	}
	m.value = compute(ctx) or {
		m.err = err
		finished = true
		return
	}
	finished = true
}

fn is_context_error(err ?IError) bool {
	e := err or { return false }
	return e.msg() in ['context canceled', 'context deadline exceeded']
}
