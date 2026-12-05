module cache

import context
import time

// lock returns a named lock with a random owner that stays held for ttl
// once acquired, so one process at a time runs a piece of work. It panics
// when ttl isn't positive.
pub fn (c &Cache) lock(name string, ttl time.Duration) &AtomicLock {
	if ttl <= 0 {
		panic('cache: the lock ${name} needs a positive lifetime, but it was given ${ttl}')
	}
	return &AtomicLock{
		cache: c
		name:  name
		owner: owner_token()
		ttl:   ttl
	}
}

// restore_lock returns a named lock held by owner, a token from an
// AtomicLock's owner, so another process or job can refresh or release
// it.
pub fn (c &Cache) restore_lock(name string, owner string) &AtomicLock {
	return &AtomicLock{
		cache: c
		name:  name
		owner: owner
	}
}

// AtomicLock lets one owner at a time hold a named resource, through a
// cache's store. Locks in a DatabaseStore hold across processes, those in
// a MemoryStore within one, and a DiscardStore's never block.
@[heap]
pub struct AtomicLock {
	cache &Cache = unsafe { nil }
	name  string
	owner string
	ttl   time.Duration
}

// owner returns the token of the lock's holder. Give it to restore_lock
// when another process must release or refresh the lock.
pub fn (l &AtomicLock) owner() string {
	return l.owner
}

// acquire takes the lock if it can at once, and reports whether it did.
// Release a lock it took, or it stays held until its ttl passes. A lock
// from restore_lock has no ttl, so acquiring it fails.
pub fn (l &AtomicLock) acquire(ctx context.Context) !bool {
	if l.ttl <= 0 {
		return error('cache: the lock ${l.name} was restored, so it has no lifetime to be acquired for')
	}
	c := l.cache.in(ctx)
	mut store := c.store
	return store.acquire_lock(ctx, c.prefix + l.name, l.owner, l.ttl)
}

// block tries for the lock until it takes it or wait passes. When wait
// passes first, it fails with a LockTimeout, which answers 423 Locked.
pub fn (l &AtomicLock) block(ctx context.Context, wait time.Duration) ! {
	deadline := time.now().add(wait)
	for {
		if l.acquire(ctx)! {
			return
		}
		now := time.now()
		if now >= deadline {
			return LockTimeout{
				name: l.name
			}
		}
		left := deadline - now
		time.sleep(if left < 250 * time.millisecond { left } else { 250 * time.millisecond })
	}
}

// run takes the lock and runs f, then releases the lock when f returns or
// panics. It returns false when another owner holds the lock, and true
// with f's error after f ran:
//
//	ran := cache.lock('rebuild-index', time.minute).run(ctx, rebuild_index)!
pub fn (l &AtomicLock) run(ctx context.Context, f fn (ctx context.Context) !) !bool {
	if !l.acquire(ctx)! {
		return false
	}
	l.holding(ctx, f)!
	return true
}

// block_run waits up to wait for the lock as block does, runs f while it
// holds it, and releases it when f returns or panics.
pub fn (l &AtomicLock) block_run(ctx context.Context, wait time.Duration, f fn (ctx context.Context) !) ! {
	l.block(ctx, wait)!
	l.holding(ctx, f)!
}

// holding runs f on the lock it holds, and releases the lock when f
// returns or panics.
fn (l &AtomicLock) holding(ctx context.Context, f fn (ctx context.Context) !) ! {
	mut outcome := Guarded{}
	l.guard(ctx, f, mut outcome)
	if msg := outcome.panicked {
		panic(msg)
	}
	if failed := outcome.failed {
		return failed
	}
}

fn (l &AtomicLock) guard(ctx context.Context, f fn (ctx context.Context) !, mut outcome Guarded) {
	defer {
		if msg := recover() {
			outcome.panicked = msg.str()
		}
		l.release(ctx) or {
			if outcome.failed == none {
				outcome.failed = err
			}
			false
		}
	}
	f(ctx) or { outcome.failed = err }
}

// refresh gives the lock its first ttl again from now while this owner
// holds it, and returns false when another owner holds it. A lock that
// expired with nobody taking it is taken again. A restored lock has no
// ttl: refresh it with refresh_for.
pub fn (l &AtomicLock) refresh(ctx context.Context) !bool {
	return l.acquire(ctx)
}

// refresh_for gives the lock a lifetime of ttl from now while this owner
// holds it, and returns false when another owner holds it. It panics when
// ttl isn't positive.
pub fn (l &AtomicLock) refresh_for(ctx context.Context, ttl time.Duration) !bool {
	if ttl <= 0 {
		panic('cache: the lock ${l.name} needs a positive lifetime, but it was given ${ttl}')
	}
	if l.owner == '' {
		return false
	}
	c := l.cache.in(ctx)
	mut store := c.store
	return store.acquire_lock(ctx, c.prefix + l.name, l.owner, ttl)
}

// is_locked reports whether any owner holds the lock.
pub fn (l &AtomicLock) is_locked(ctx context.Context) !bool {
	c := l.cache.in(ctx)
	mut store := c.store
	return store.lock_owner(ctx, c.prefix + l.name)! != ''
}

// is_owned reports whether this owner holds the lock.
pub fn (l &AtomicLock) is_owned(ctx context.Context) !bool {
	c := l.cache.in(ctx)
	mut store := c.store
	owner := store.lock_owner(ctx, c.prefix + l.name)!
	return owner != '' && owner == l.owner
}

// release frees the lock if this owner still holds it, and reports
// whether it did.
pub fn (l &AtomicLock) release(ctx context.Context) !bool {
	if l.owner == '' {
		return false
	}
	c := l.cache.in(ctx)
	mut store := c.store
	return store.release_lock(ctx, c.prefix + l.name, l.owner)
}

// force_release deletes the lock, whoever holds it.
pub fn (l &AtomicLock) force_release(ctx context.Context) ! {
	c := l.cache.in(ctx)
	mut store := c.store
	store.release_lock(ctx, c.prefix + l.name, '')!
}

// LockTimeout is the error of block when the lock stays held by another
// owner. It answers 423 Locked.
pub struct LockTimeout {
	Error
pub:
	name string // the lock that stayed held
}

pub fn (e LockTimeout) msg() string {
	return 'cache: the lock ' + e.name + ' is held by someone else'
}

pub fn (e LockTimeout) code() int {
	return 423
}
