module auth

import context
import crypto.hmac
import crypto.rand
import crypto.sha256
import crypto.subtle
import encoding.base32
import json2
import sync
import laravel.cookie
import laravel.crypt
import laravel.foundation
import laravel.hash
import laravel.session
import laravel.validation
import laravel.web

const remember_cookie = 'remember_web'
const fingerprint_key = '_auth.web.fingerprint'
const failed = 'These credentials do not match our records.'

// Session is the session guard: on the web group, after StartSession, it
// finds the logged-in user of type U from the session or the remember-me
// cookie. username is the column users log in with, email when empty.
pub struct Session[U] {
pub:
	username string
}

pub fn (m Session[U]) handle(mut r web.Request, next web.Next) web.Response {
	if !r.has_session() {
		return web.fail(error('auth: Session[${typeof[U]().name}] needs a session: append it to the web middleware group, after StartSession'))
	}
	username := if m.username != '' { m.username } else { 'email' }
	accounts := new_accounts[U](r, username) or { return web.fail(err) }
	mut g := &Guard[U]{
		accounts: accounts
		username: username
		sess:     r.session()
	}
	if sent := r.cookie(remember_cookie) {
		g.sent = decode_remembered(sent.value)
	}
	acting := acting_as[U](r)
	if a := acting {
		g.acting = true
		g.set(a)
	} else {
		loaded, ok := g.load(r) or { return web.fail(err) }
		if ok {
			g.set(loaded)
		}
	}
	r.ctx = with_current(r.ctx, Current(g))
	mut res := next(mut r)
	if c := g.queued_cookie() {
		res = res.with_cookie(c)
	}
	return res
}

// Accounts finds users and checks their passwords.
struct Accounts[U] {
	users    Users[U]
	signer   [][]u8
	hasher   hash.Hasher
}

fn new_accounts[U](r &web.Request, username string) !Accounts[U] {
	encrypter := crypt.from(r)!
	return Accounts[U]{
		users:  users_of[U](r, username)
		signer: encrypter.keys()
		hasher: hash.from(r)
	}
}

// Remembered is the remember-me cookie's value.
struct Remembered {
	id          string
	token       string
	fingerprint string
}

fn decode_remembered(value string) ?Remembered {
	v := json2.decode[json2.Any](value) or { return none }
	if v !is map[string]json2.Any {
		return none
	}
	m := v.as_map()
	return Remembered{
		id:          (m['id'] or { json2.Any('') }).str()
		token:       (m['token'] or { json2.Any('') }).str()
		fingerprint: (m['fingerprint'] or { json2.Any('') }).str()
	}
}

fn encode_remembered(r Remembered) string {
	return json2.Any({
		'id':          json2.Any(r.id)
		'token':       json2.Any(r.token)
		'fingerprint': json2.Any(r.fingerprint)
	}).json_str()
}

// Guard is a request's authentication of a user of type U.
@[heap]
pub struct Guard[U] {
mut:
	accounts Accounts[U]
	username string
	sess     &session.Session = unsafe { nil }
	sent     ?Remembered
	acting   bool
	mu       &sync.Mutex = sync.new_mutex()
	user     ?U
	token    string
	queued   ?cookie.Cookie
}

fn (mut g Guard[U]) current_user() ?U {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	return g.user
}

fn (mut g Guard[U]) set(u ?U) {
	g.mu.lock()
	g.user = u
	g.mu.unlock()
}

fn (g &Guard[U]) user_ref() foundation.UserRef {
	mut m := unsafe { g }
	u := m.current_user() or { return foundation.UserRef{
		type_name: typeof[U]().name
	} }
	return foundation.UserRef{
		type_name: typeof[U]().name
		ptr:       voidptr(&U{
			...u
		})
	}
}

fn (g &Guard[U]) user_id() string {
	mut m := unsafe { g }
	u := m.current_user() or { return '' }
	return field_id(u)
}

// load returns the session's user, or the remember-me cookie's, and false
// for a guest.
fn (mut g Guard[U]) load(ctx context.Context) !(U, bool) {
	mut s := g.sess
	if id := session.value[string](mut s, session.user_id_key) {
		fingerprint := session.value[string](mut s, fingerprint_key) or { '' }
		found, ok := g.accounts.users.find(ctx, id)!
		if ok && g.fingerprint_matches(found, fingerprint) {
			return found, true
		}
		s.invalidate()
		g.forget_remember_cookie()
		return U{}, false
	}
	sent := g.sent or { return U{}, false }
	found, ok := g.accounts.users.find(ctx, sent.id)!
	if !ok || !g.remembered_by(found, sent) {
		g.forget_remember_cookie()
		return U{}, false
	}
	g.start_session(found)
	g.mu.lock()
	g.token = sent.token
	g.mu.unlock()
	return found, true
}

fn (g &Guard[U]) remembered_by(u U, sent Remembered) bool {
	token := field_remember_token(u)
	matches := token != '' && subtle.constant_time_compare(token.bytes(), sent.token.bytes()) == 1
	return matches && g.fingerprint_matches(u, sent.fingerprint)
}

// validate returns the user whose username and password match, and false
// when none does.
fn (a Accounts[U]) validate(ctx context.Context, login string, password string) !(U, bool) {
	found, ok := a.users.find_for_login(ctx, login)!
	hashed := if ok { field_password(found) } else { '' }
	if !a.hasher.check_login(password, hashed) || !ok {
		return U{}, false
	}
	mut u := found
	if a.hasher.needs_rehash(hashed) && password.len <= hash.max_bytes {
		rehashed := a.hasher.make(password)!
		a.users.update_password(ctx, mut u, rehashed)!
		return a.users.find(ctx, field_id(u))!
	}
	return u, true
}

fn (mut g Guard[U]) attempt(ctx context.Context, login string, password string, remember bool) ! {
	g.require_session('attempt')!
	u, ok := g.accounts.validate(ctx, login, password)!
	if !ok {
		return web.InputError{
			fields: validation.Errors([
				validation.FieldError{
					field:    g.username
					messages: [failed]
				},
			])
		}
	}
	g.login(ctx, u, remember)!
}

fn (mut g Guard[U]) login(ctx context.Context, given U, remember bool) ! {
	g.require_session('login')!
	mut u := given
	if remember {
		mut token := field_remember_token(u)
		if token == '' {
			token = new_token()
			g.accounts.users.update_remember_token(ctx, mut u, token)!
		}
		g.queue_remember_cookie(u, token)
	}
	g.start_session(u)
	g.set(u)
}

fn (mut g Guard[U]) logout(ctx context.Context) ! {
	g.require_session('logout')!
	if mut u := g.current_user() {
		g.accounts.users.update_remember_token(ctx, mut u, new_token())!
	}
	g.forget_remember_cookie()
	mut s := g.sess
	s.invalidate()
	g.mu.lock()
	g.user = none
	g.token = ''
	g.mu.unlock()
}

fn (mut g Guard[U]) check_password(password string) bool {
	u := g.current_user() or { return false }
	return hash.check(password, field_password(u))
}

fn (mut g Guard[U]) update_password(ctx context.Context, password string) ! {
	g.require_session('update_password')!
	mut u := g.current_user() or { return Unauthenticated{} }
	hashed := g.accounts.hasher.make(password)!
	g.accounts.users.update_password(ctx, mut u, hashed)!
	fresh, ok := g.accounts.users.find(ctx, field_id(u))!
	if !ok {
		return g.logout(ctx)
	}
	g.start_session(fresh)
	mut s := g.sess
	s.destroy_other_sessions(field_id(fresh))
	token := g.remember_token(fresh)
	if token != '' {
		g.queue_remember_cookie(fresh, token)
	}
	g.set(fresh)
}

fn (g &Guard[U]) email_verified() (bool, bool) {
	mut m := unsafe { g }
	u := m.current_user() or { return false, false }
	return field_email_verified(u), true
}

fn (mut g Guard[U]) start_session(u U) {
	mut s := g.sess
	s.regenerate()
	session.put(mut s, session.user_id_key, field_id(u))
	session.put(mut s, fingerprint_key, g.fingerprint(u))
}

fn (mut g Guard[U]) remember_token(u U) string {
	g.mu.lock()
	token := g.token
	g.mu.unlock()
	if token != '' {
		return token
	}
	if sent := g.sent {
		if sent.id == field_id(u) && sent.token == field_remember_token(u) {
			return sent.token
		}
	}
	return ''
}

fn (mut g Guard[U]) queue_remember_cookie(u U, token string) {
	value := encode_remembered(Remembered{field_id(u), token, g.fingerprint(u)})
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	g.token = token
	g.queued = cookie.forever(remember_cookie, value)
}

fn (mut g Guard[U]) forget_remember_cookie() {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	if g.sent != none || g.token != '' {
		g.queued = cookie.forget(remember_cookie)
	}
}

fn (mut g Guard[U]) queued_cookie() ?cookie.Cookie {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	return g.queued
}

fn (g &Guard[U]) require_session(operation string) ! {
	if g.sess != unsafe { nil } {
		return
	}
	return error('auth: ${operation} needs a session, but this request\'s user came from a request guard or auth.with_user: use it on routes that run auth.Session')
}

// fingerprint signs the user's password hash, so a changed password ends
// the user's other sessions and remember-me cookies.
fn (g &Guard[U]) fingerprint(u U) string {
	return hmac_sha256(g.accounts.signer[0], field_password(u))
}

fn (g &Guard[U]) fingerprint_matches(u U, fingerprint string) bool {
	for key in g.accounts.signer {
		if hmac.equal(hmac_sha256(key, field_password(u)).bytes(), fingerprint.bytes()) {
			return true
		}
	}
	return false
}

fn hmac_sha256(key []u8, value string) string {
	return hmac.new(key, value.bytes(), sha256.sum, sha256.block_size).hex()
}

// new_token returns a random remember-me token, as Go's two rand.Text:
// 52 base32 characters.
fn new_token() string {
	return rand_text() + rand_text()
}

fn rand_text() string {
	bytes := rand.bytes(16) or { panic(err) }
	return base32.encode_to_string(bytes)[..26]
}

// attempt logs in the user whose username and password match, or fails
// with the username field's "These credentials do not match our records."
pub fn attempt(mut r web.Request, login string, password string, remember bool) ! {
	mut c := current_of(r)
	c.attempt(r, login, password, remember)!
}

// login logs a user in, remembering them in a cookie when remember is set.
pub fn login[U](mut r web.Request, u U, remember bool) ! {
	mut g := guard_of[U](r)
	g.login(r, u, remember)!
}

// logout logs the user out and invalidates the session.
pub fn logout(mut r web.Request) ! {
	mut c := current_of(r)
	c.logout(r)!
}

// check_password reports whether password is the logged-in user's.
pub fn check_password(r &web.Request, password string) bool {
	mut c := current_of(r)
	return c.check_password(password)
}

// update_password changes the logged-in user's password and ends their
// other sessions.
pub fn update_password(mut r web.Request, password string) ! {
	mut c := current_of(r)
	c.update_password(r, password)!
}

// validate returns the user whose username and password match, without
// logging them in, and false when none does.
pub fn validate[U](r &web.Request, login string, password string) !(U, bool) {
	if c := find(r) {
		if c is Guard[U] {
			if c.sess != unsafe { nil } {
				return c.accounts.validate(r, login, password)
			}
		}
	}
	accounts := Accounts[U]{
		users:  users_of[U](r, 'email')
		hasher: hash.from(r)
	}
	return accounts.validate(r, login, password)
}
