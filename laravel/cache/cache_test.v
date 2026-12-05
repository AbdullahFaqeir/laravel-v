module cache

import context
import time
import laravel.date

struct Profile {
	name  string
	posts int
}

// memory returns a cache on a memory store, a context on a stopped clock,
// and the clock, which a test moves to make values expire.
fn memory() (&Cache, context.Context, &date.Clock) {
	mut clock := date.new_clock()
	clock.stop_at(time.now())
	ctx := date.with_clock(context.background(), clock)
	return new(new_memory_store(), 'app_'), ctx, clock
}

fn pass(mut clock date.Clock, d time.Duration) {
	clock.stop_at(clock.now().add(d))
}

fn test_values_read_back_as_the_type_asked_for() {
	c, ctx, mut clock := memory()
	c.put(ctx, 'user:1', Profile{'Taylor', 12}, time.minute)!
	got, found := c.get[Profile](ctx, 'user:1')!
	assert found && got == Profile{'Taylor', 12}
	if _, _ := c.get[int](ctx, 'user:1') {
		assert false, 'a profile read as an int'
	}
	_, missing := c.get[string](ctx, 'user:2')!
	assert !missing
	c.forget(ctx, 'user:1')!
	assert !c.has(ctx, 'user:1')!
	c.put(ctx, 'user:1', 'Taylor', time.minute)!
	pass(mut clock, time.hour)
	assert !c.has(ctx, 'user:1')!
}
