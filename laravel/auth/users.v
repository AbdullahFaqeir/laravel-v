module auth

import context
import time
import laravel.date
import laravel.db
import laravel.foundation
import laravel.model

// Users loads and updates the accounts of user type U, as the Go port's
// auth.Users. ModelUsers queries U's table; register another with
// laravel.users[U] in Options.users to choose which accounts may log in,
// such as leaving out suspended ones. find and find_for_login return false
// when no user matches: a user find leaves out is logged out.
//
// V doesn't find a generic interface's methods through an embedded
// struct, so a provider implements all four, keeping a ModelUsers field
// for the ones it doesn't change. verify_email also needs
// mark_email_as_verified (EmailVerifier).
pub interface Users[U] {
	find(ctx context.Context, id string) !(U, bool)
	find_for_login(ctx context.Context, login string) !(U, bool)
	update_password(ctx context.Context, mut u U, hashed string) !
	update_remember_token(ctx context.Context, mut u U, token string) !
}

// UsersBox keeps an application's Users for a user type, behind the
// pointer that the application stores by the type's name.
@[heap]
pub struct UsersBox[U] {
pub:
	users Users[U]
}

// users_of returns the application's Users for U, or ModelUsers that log
// in by username.
fn users_of[U](ctx context.Context, username string) Users[U] {
	if app := foundation.app_from(ctx) {
		if p := app.users[typeof[U]().name] {
			box := unsafe { &UsersBox[U](p) }
			return box.users
		}
	}
	return Users[U](ModelUsers[U]{
		username: username
	})
}

// ModelUsers finds users as models of type U, logging in by a username
// column (email when empty).
pub struct ModelUsers[U] {
pub:
	username string
}

// find returns the user with an ID, and false when there is none.
pub fn (m ModelUsers[U]) find(ctx context.Context, id string) !(U, bool) {
	u := model.find[U](ctx, id) or {
		if db.is_not_found(err) {
			return U{}, false
		}
		return err
	}
	return u, true
}

// find_for_login returns the user with a username, and false when there
// is none.
pub fn (m ModelUsers[U]) find_for_login(ctx context.Context, login string) !(U, bool) {
	column := if m.username != '' { m.username } else { 'email' }
	u := model.query[U]().where(column, '=', login).first(ctx) or {
		if db.is_not_found(err) {
			return U{}, false
		}
		return err
	}
	return u, true
}

pub fn (m ModelUsers[U]) update_password(ctx context.Context, mut u U, hashed string) ! {
	mut values := db.Values(map[string]db.Value{})
	values['password'] = hashed
	model.update(ctx, mut u, values)!
}

pub fn (m ModelUsers[U]) update_remember_token(ctx context.Context, mut u U, token string) ! {
	mut values := db.Values(map[string]db.Value{})
	values['remember_token'] = token
	$for f in U.fields {
		if f.name == 'updated_at' {
			values['updated_at'] = db.raw('updated_at')
		}
	}
	model.query[U]().where('id', '=', field_id(u)).update(ctx, values)!
	set_remember_token(mut u, token)
}

// mark_email_as_verified sets the user's email_verified_at to now, for
// verify_email: ModelUsers is an EmailVerifier.
pub fn (m ModelUsers[U]) mark_email_as_verified(ctx context.Context, mut u U) ! {
	mut values := db.Values(map[string]db.Value{})
	values['email_verified_at'] = date.now(ctx)
	model.update(ctx, mut u, values)!
}

// The fields a user needs: id, password, remember_token, and
// email_verified (a bool) or email_verified_at (a time) for verification.

fn field_id[U](u U) string {
	$for f in U.fields {
		if f.name == 'id' {
			v := u.$(f.name)
			return '${v}'
		}
	}
	panic('auth: users log in with an id field, but ${typeof[U]().name} has none: add id i64')
}

fn field_text[U](u U, name string) string {
	$for f in U.fields {
		if f.name == name {
			$if f.typ is string {
				return u.$(f.name)
			} $else $if f.typ is ?string {
				return u.$(f.name) or { '' }
			} $else {
				panic('auth: ${typeof[U]().name}.${name} must be a string or a ?string')
			}
		}
	}
	panic('auth: users log in with a ${name} field, but ${typeof[U]().name} has none: add ${name} string')
}

fn field_password[U](u U) string {
	return field_text(u, 'password')
}

fn field_remember_token[U](u U) string {
	return field_text(u, 'remember_token')
}

fn set_remember_token[U](mut u U, token string) {
	$for f in U.fields {
		if f.name == 'remember_token' {
			$if f.typ is string {
				u.$(f.name) = token
			} $else $if f.typ is ?string {
				u.$(f.name) = ?string(token)
			}
		}
	}
}

fn field_email_verified[U](u U) bool {
	$for f in U.fields {
		if f.name == 'email_verified' {
			$if f.typ is bool {
				return u.$(f.name)
			}
		}
	}
	$for f in U.fields {
		if f.name == 'email_verified_at' {
			$if f.typ is ?time.Time {
				if t := u.$(f.name) {
					return t.unix() != 0 || t.year > 1
				}
				return false
			} $else $if f.typ is time.Time {
				return u.$(f.name).year > 1
			}
		}
	}
	panic('auth: ${typeof[U]().name} has no email_verified_at ?time.Time field')
}
