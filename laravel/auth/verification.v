module auth

import context
import crypto.sha1
import crypto.subtle
import time
import laravel.mail
import laravel.urls
import laravel.web

// verification_lifetime is how long a verification link works.
const verification_lifetime = time.hour

// InvalidVerificationLink is a verification link that isn't the
// logged-in user's: another user's, or one sent to an address the user
// has since changed. It answers 403.
pub struct InvalidVerificationLink {
	Error
}

pub fn (e InvalidVerificationLink) msg() string {
	return 'This verification link is invalid.'
}

pub fn (e InvalidVerificationLink) code() int {
	return 403
}

// EmailVerifier is a Users that stores that a user verified their email,
// as ModelUsers does: verify_email needs one.
pub interface EmailVerifier[U] {
	mark_email_as_verified(ctx context.Context, mut u U) !
}

// verification_link returns a user's link to verify their email: a signed
// URL of the route named verification.verify, with the user's ID in {id}
// and a hash of their email in {hash}, that works for an hour.
pub fn verification_link[U](r &web.Request, u U) !string {
	return urls.temporary_signed_route(r, 'verification.verify', verification_lifetime, {
		'id':   field_id(u)
		'hash': email_hash(field_text(u, 'email'))
	})
}

// send_verification_link sends a user who hasn't verified their email the
// link to, as VerificationEmail, which it queues through mail.to(user): U
// is a mail.Recipient. It does nothing for a user who has.
pub fn send_verification_link[U](r &web.Request, u U) ! {
	if field_email_verified(u) {
		return
	}
	link := verification_link(r, u)!
	$if U is mail.Recipient {
		address := u.mail_address()
		mail.to(mail.Address{
			name:  address.name
			email: address.email
		}).queue(r, VerificationEmail{
			url: link
		})!
	} $else {
		return error('auth: send_verification_link sends the email to the user, so ${typeof[U]().name} needs a mail_address() mail.Address method; or send it yourself with send_verification_link_with')
	}
}

// send_verification_link_with is send_verification_link with an email of
// the application's own: send sends the user their link.
pub fn send_verification_link_with[U](r &web.Request, u U, send fn (ctx context.Context, user U, link string) !) ! {
	if field_email_verified(u) {
		return
	}
	link := verification_link(r, u)!
	send(r, u, link)!
}

// VerificationEmail is the email that send_verification_link queues, with
// the link in url. Its view is laravel::auth.verify-email, which an
// application replaces with resources/views/vendor/laravel/auth/verify-email.html.
pub struct VerificationEmail {
pub:
	url string
}

pub fn (m VerificationEmail) build() mail.Message {
	return mail.Message{
		subject: 'Verify your email address'
		view:    'laravel::auth.verify-email'
		data:    mail.data(LinkEmail{
			url:     m.url
			minutes: int(verification_lifetime / time.minute)
		})
	}
}

// verify_email marks the logged-in user's email as verified from the link
// that verification_link made, on the route named verification.verify,
// and returns the user:
//
//	route.get('/email/verify/{id}/{hash}', fn (mut r web.Request) web.Response {
//		auth.verify_email[User](mut r) or { return web.fail(err) }
//		return web.redirect('/dashboard')
//	}).name('verification.verify')
//
// It fails with 403 for a link that was changed ("Invalid signature."),
// one over an hour old ("This link has expired."), and with
// InvalidVerificationLink for another user's link or one sent to an
// address the user has since changed. A guest fails with Unauthenticated.
pub fn verify_email[U](mut r web.Request) !U {
	mut g := guard_of[U](r)
	u := g.current_user() or { return Unauthenticated{} }
	check_verification_link(r, u)!
	if field_email_verified(u) {
		return u
	}
	a := accounts_of[U](r)!
	users := a.users
	// The application's own Users are checked for the method; the default
	// ModelUsers has it, which V 0.5 doesn't always see through the generic
	// interface when U comes from another module.
	if users is ModelUsers[U] {
		mut marked := u
		users.mark_email_as_verified(r, mut marked)!
	} else if users is EmailVerifier[U] {
		verifier := EmailVerifier[U](users)
		mut marked := u
		verifier.mark_email_as_verified(r, mut marked)!
	} else {
		return error("auth: verify_email stores the verification with the application's Users for ${typeof[U]().name}, which have no mark_email_as_verified method: add one, or use auth.ModelUsers")
	}
	fresh, found := a.users.find(r, field_id(u))!
	if !found {
		return Unauthenticated{}
	}
	g.set(fresh)
	return fresh
}

fn check_verification_link[U](r &web.Request, u U) ! {
	urls.verify(r, r.raw_path, r.raw_query) or {
		if err is urls.ExpiredSignature {
			return web.HttpError{
				status:  403
				message: 'This link has expired.'
				cause:   err
			}
		}
		if err is urls.InvalidSignature {
			return web.HttpError{
				status:  403
				message: 'Invalid signature.'
				cause:   err
			}
		}
		return err
	}
	id_matches := subtle.constant_time_compare(r.path_value('id').bytes(), field_id(u).bytes())
	hash_matches := subtle.constant_time_compare(r.path_value('hash').bytes(), email_hash(field_text(u,
		'email')).bytes())
	if id_matches & hash_matches != 1 {
		return InvalidVerificationLink{}
	}
}

// email_hash is the SHA-1 of an email address in hex, as Laravel's
// verification links carry it.
fn email_hash(email string) string {
	return sha1.hexhash(email)
}
