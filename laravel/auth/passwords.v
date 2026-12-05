module auth

import context
import crypto.hmac
import time
import laravel.cache
import laravel.date
import laravel.mail
import laravel.urls
import laravel.validation
import laravel.web

// reset_lifetime is how long a reset link works.
const reset_lifetime = time.hour

// resend_window is how long after a link is sent that asking for another
// sends nothing.
const resend_window = time.minute

const invalid_reset = 'This password reset token is invalid.'

// ResetEntry is what the cache keeps for a user's reset link: the token's
// keyed signature, never the token, and when the link was sent, in Unix
// milliseconds.
struct ResetEntry {
pub:
	signature string
	created   i64
}

// send_reset_link sends the user whose username is email a link to reset
// their password, as ResetPasswordEmail, which it queues through mail.to(user): U is a
// mail.Recipient. The link goes to the route named password.reset, with
// the token in its {token} parameter and the email in the query:
//
//	route.post('/forgot-password', fn (mut r web.Request) web.Response {
//		form := r.validate[ForgotPassword]() or { return web.fail(err) }
//		auth.send_reset_link[User](mut r, form.email) or { return web.fail(err) }
//		return web.back().with('status', "If that email has an account, we've sent it a reset link.")
//	})
//
// It does nothing for an email that has no account, so the response
// doesn't tell whether one exists, and nothing within a minute of the last
// link it sent the user. The cache's default store keeps a keyed hash of
// the token: a link works once, for an hour, and a new link replaces the
// old one. Every server must share the store, so the memory store doesn't
// work behind a load balancer, and the discard store doesn't work at all.
pub fn send_reset_link[U](mut r web.Request, email string) ! {
	u, link, key, ok := new_reset_link[U](mut r, email)!
	if !ok {
		return
	}
	$if U is mail.Recipient {
		address := u.mail_address()
		mail.to(mail.Address{
			name:  address.name
			email: address.email
		}).queue(r, ResetPasswordEmail{
			url: link
		}) or {
			forget_reset(r, key)
			return err
		}
	} $else {
		forget_reset(r, key)
		return error('auth: send_reset_link sends the email to the user, so ${typeof[U]().name} needs a mail_address() mail.Address method; or send it yourself with send_reset_link_with')
	}
}

// send_reset_link_with is send_reset_link with an email of the
// application's own: send sends the user their link. When send fails, the
// link is forgotten, so asking again sends a new one at once.
pub fn send_reset_link_with[U](mut r web.Request, email string, send fn (ctx context.Context, u U, link string) !) ! {
	u, link, key, ok := new_reset_link[U](mut r, email)!
	if !ok {
		return
	}
	send(r, u, link) or {
		forget_reset(r, key)
		return err
	}
}

// new_reset_link makes a reset link for the user whose username is email,
// and keeps its token's signature: it returns the user, the link and the
// cache key, and false for an email without an account, or within a
// minute of the user's last link.
fn new_reset_link[U](mut r web.Request, email string) !(U, string, string, bool) {
	a := accounts_of[U](r)!
	u, found := a.users.find_for_login(r, email)!
	if !found {
		return U{}, '', '', false
	}
	key := reset_key(u)
	entry, sent := cache.get[ResetEntry](r, key)!
	now := date.now(r)
	if sent && now.unix_milli() - entry.created < resend_window.milliseconds() {
		return U{}, '', '', false
	}
	token := new_token()
	link := urls.route(r, 'password.reset', {
		'token': token
		'email': email
	})!
	cache.put(r, key, ResetEntry{
		signature: sign(a.signer, token + '\n' + email)
		created:   now.unix_milli()
	}, reset_lifetime)!
	return u, link, key, true
}

// forget_reset forgets a link that failed to send, so the user can ask
// again at once.
fn forget_reset(r &web.Request, key string) {
	cache.forget(r, key) or { web.report(r, err) }
}

// ResetPasswordEmail is the email that send_reset_link queues, with the
// link in url. Its view is laravel::auth.reset-password, which an
// application replaces with resources/views/vendor/laravel/auth/reset-password.html.
pub struct ResetPasswordEmail {
pub:
	url string
}

pub fn (m ResetPasswordEmail) build() mail.Message {
	return mail.Message{
		subject: 'Reset your password'
		view:    'laravel::auth.reset-password'
		data:    mail.data(LinkEmail{
			url:     m.url
			minutes: int(reset_lifetime / time.minute)
		})
	}
}

// LinkEmail is the data of the emails that send a link: the link, and how
// many minutes it works for.
struct LinkEmail {
pub:
	url     string
	minutes int
}

// validate_reset_token returns the user whose reset link has this email
// and token, and false when the token isn't the one sent to the email,
// such as to show the reset form only for a link that works.
pub fn validate_reset_token[U](r &web.Request, email string, token string) !(U, bool) {
	a := accounts_of[U](r)!
	u, _, ok := a.valid_reset(r, email, token)!
	return u, ok
}

// reset_password sets the password of the user whose reset link has this
// email and token, ends the user's other sessions, and returns the user.
// The link stops working. It fails with the email field's "This password
// reset token is invalid." for a token that isn't the one sent to the
// email, one that was used, or one over an hour old; of two resets with
// one token at once, one wins.
pub fn reset_password[U](mut r web.Request, email string, token string, password string) !U {
	a := accounts_of[U](r)!
	mut u, entry, ok := a.valid_reset(r, email, token)!
	if !ok {
		return invalid_reset_error()
	}
	hashed := a.hasher.make(password)!
	spent := cache.compare_and_swap(r, reset_key(u), entry, ResetEntry{}, resend_window)!
	if !spent {
		return invalid_reset_error()
	}
	a.users.update_password(r, mut u, hashed)!
	fresh, found := a.users.find(r, field_id(u))!
	if !found {
		return invalid_reset_error()
	}
	if r.has_session() {
		mut s := r.session()
		s.destroy_other_sessions(field_id(fresh))
	}
	return fresh
}

// valid_reset returns the user whose reset entry signs this token and
// email, with the entry, and false when there's none.
fn (a Accounts[U]) valid_reset(ctx context.Context, email string, token string) !(U, ResetEntry, bool) {
	u, found := a.users.find_for_login(ctx, email)!
	if !found {
		return U{}, ResetEntry{}, false
	}
	entry, ok := cache.get[ResetEntry](ctx, reset_key(u))!
	if !ok || entry.signature == '' {
		return U{}, ResetEntry{}, false
	}
	if !verify_signature(a.signer, token + '\n' + email, entry.signature) {
		return U{}, ResetEntry{}, false
	}
	return u, entry, true
}

fn reset_key[U](u U) string {
	return 'password_reset:web:' + field_id(u)
}

fn invalid_reset_error() IError {
	return web.InputError{
		fields: validation.Errors([
			validation.FieldError{
				field:    'email'
				messages: [invalid_reset]
			},
		])
	}
}

// accounts_of returns the accounts that password resets and email
// verification use: the session guard's for U, or else U's users logging
// in by email.
fn accounts_of[U](r &web.Request) !Accounts[U] {
	if c := find(r) {
		if c is Guard[U] {
			if c.sess != unsafe { nil } {
				return c.accounts
			}
		}
	}
	return new_accounts[U](r, 'email')
}

// sign signs a value with the application's current key.
fn sign(signer [][]u8, value string) string {
	return hmac_sha256(signer[0], value)
}

// verify_signature reports whether any of the application's keys signed
// value, so signatures keep working after the key rotates.
fn verify_signature(signer [][]u8, value string, signature string) bool {
	for key in signer {
		if hmac.equal(hmac_sha256(key, value).bytes(), signature.bytes()) {
			return true
		}
	}
	return false
}
