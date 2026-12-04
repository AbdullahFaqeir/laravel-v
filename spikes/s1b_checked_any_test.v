// Spike 1b: can a generic helper do a *checked* downcast from an empty
// interface, so services_of[WrongType](ctx) returns none instead of garbage?
module main

import context

struct Services {
	key string
}

struct Other {
	x int
}

fn get[T](ctx context.Context, key string) ?&T {
	v := ctx.value(key)?
	if v is &T {
		return v
	}
	return none
}

fn test_checked_generic_downcast() {
	s := &Services{
		key: 'k'
	}
	mut bg := context.background()
	ctx := context.with_value(bg, 'svc', context.Any(s))
	got := get[Services](ctx, 'svc') or { panic('expected Services') }
	assert got.key == 'k'
	if _ := get[Other](ctx, 'svc') {
		assert false, 'wrong type must not match'
	}
}
