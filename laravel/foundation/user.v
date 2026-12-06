module foundation

import context

// UserRef is the logged-in user of a request, whose type the code holding
// it doesn't know, as the auth middleware sees it: its type's name and a
// pointer to a copy of it, nil for a guest.
pub struct UserRef {
pub:
	type_name string
	ptr       voidptr
}

const user_key = 'laravel.foundation.user'

@[heap]
struct UserSource {
	current fn () UserRef = unsafe { nil }
}

// with_user_source returns a context whose current_user calls source, as
// the auth middleware gives its requests.
pub fn with_user_source(ctx context.Context, source fn () UserRef) context.Context {
	return context.with_value(ctx, user_key, context.Any(&UserSource{source}))
}

// current_user returns the request's user, or none when no auth middleware
// ran for the context.
pub fn current_user(ctx context.Context) ?UserRef {
	value := ctx.value(user_key) or { return none }
	if value is &UserSource {
		return value.current()
	}
	return none
}
