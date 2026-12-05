module auth

import context
import laravel.web

// Ability decides whether a user may do something, such as update a post,
// as the Go port's auth.Ability and auth.GuestAbility: its check returns
// nothing to allow the action, a Denial (from allow or deny) to deny it,
// or any other error, such as a database failure, to fail the request.
// Make one with ability, which denies guests without asking, or with
// guest_ability, whose check also runs for guests and gets none:
//
//	fn update_post(post Post) auth.Ability[User] {
//		return auth.ability[User](fn [post] (_ context.Context, u User) ! {
//			if u.id != post.user_id {
//				return auth.deny('You do not own this post.')
//			}
//		})
//	}
pub struct Ability[U] {
	user  fn (ctx context.Context, u U) !  = unsafe { nil }
	guest fn (ctx context.Context, u ?U) ! = unsafe { nil }
}

// ability returns an Ability that denies guests and asks check for users.
pub fn ability[U](check fn (ctx context.Context, u U) !) Ability[U] {
	return Ability[U]{
		user: check
	}
}

// guest_ability returns an Ability whose check also runs for guests, with
// none for the user.
pub fn guest_ability[U](check fn (ctx context.Context, u ?U) !) Ability[U] {
	return Ability[U]{
		guest: check
	}
}

// guests reports whether a's check also runs for guests.
pub fn (a Ability[U]) guests() bool {
	return a.guest != unsafe { nil }
}

// allowed reports whether ctx's user (or guest) may, as can does; the
// view helpers can and cannot call it.
pub fn (a Ability[U]) allowed(ctx context.Context) !bool {
	return can[U](ctx, a)
}

// run checks a for u, a guest when u is none.
fn (a Ability[U]) run(ctx context.Context, u ?U) ! {
	if a.guest != unsafe { nil } {
		return a.guest(ctx, u)
	}
	found := u or { return allow(false) }
	if a.user == unsafe { nil } {
		return allow(false)
	}
	return a.user(ctx, found)
}

// Denial is the error of an ability that doesn't allow the action: a 403
// Forbidden unless deny_as_not_found or deny_with_status chose another
// status.
pub struct Denial {
	Error
pub:
	status  int
	message string
}

// msg returns the denial's message, or its status's reason phrase.
pub fn (d Denial) msg() string {
	return if d.message != '' { d.message } else { web.reason(d.status) }
}

pub fn (d Denial) code() int {
	return d.status
}

// unauthorized is the message of a denial without one of its own.
const unauthorized = 'This action is unauthorized.'

// allow returns nothing when allowed is true, and otherwise a 403 Denial
// saying "This action is unauthorized.".
pub fn allow(allowed bool) ! {
	if !allowed {
		return Denial{
			status:  403
			message: unauthorized
		}
	}
}

// deny returns a 403 Denial with a message saying why.
pub fn deny(message string) IError {
	return Denial{
		status:  403
		message: message
	}
}

// deny_as_not_found returns a 404 Denial, so that a visitor who may not
// see a record can't tell that it exists.
pub fn deny_as_not_found() IError {
	return deny_with_status(404)
}

// deny_with_status returns a Denial with the status and its reason phrase.
pub fn deny_with_status(status int) IError {
	return Denial{
		status: status
	}
}

// can reports whether ctx's user may, as authorize decides: a denial is
// false, and any other failure of the ability is an error.
pub fn can[U](ctx context.Context, a Ability[U]) !bool {
	return allowed(authorize_result[U](ctx, a))
}

// authorize checks the ability for ctx's user: nothing when allowed, a
// Denial when not, or the ability's own failure. It panics when ctx has no
// authentication for U, as user does.
pub fn authorize[U](ctx context.Context, a Ability[U]) ! {
	return authorize_for[U](ctx, user[U](ctx), a)
}

// allows reports whether u (a guest when none) may, without reading a user
// from a context: for another user, or for a subject such as a team.
pub fn allows[U](ctx context.Context, u ?U, a Ability[U]) !bool {
	return allowed(authorize_for_result[U](ctx, u, a))
}

// authorize_for checks the ability for u (a guest when none), without
// reading a user from ctx.
pub fn authorize_for[U](ctx context.Context, u ?U, a Ability[U]) ! {
	return a.run(ctx, u)
}

fn authorize_result[U](ctx context.Context, a Ability[U]) ?IError {
	authorize[U](ctx, a) or { return err }
	return none
}

fn authorize_for_result[U](ctx context.Context, u ?U, a Ability[U]) ?IError {
	authorize_for[U](ctx, u, a) or { return err }
	return none
}

// allowed splits an ability's failure into whether it allowed the action
// and an error.
fn allowed(failure ?IError) !bool {
	err := failure or { return true }
	if err is Denial {
		return false
	}
	return err
}
