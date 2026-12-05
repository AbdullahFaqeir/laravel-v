// The Go port's auth/auth_test.go tests of logging in and out.
module laraveltest

import context
import crypto.sha1
import time
import laravel
import laravel.auth
import laravel.config
import laravel.db
import laravel.db.sqlite
import laravel.hash
import laravel.mail
import laravel.mailtest
import laravel.middleware
import laravel.model
import laravel.rate
import laravel.routing
import laravel.schema
import laravel.session
import laravel.urls
import laravel.validation
import laravel.validation.rule
import laravel.web

struct AuthUser {
pub mut:
	id                i64
	name              string
	email             string
	email_verified_at ?time.Time
	password          string
	remember_token    ?string
	api_token         ?string
	is_admin          bool
	created_at        time.Time
	updated_at        time.Time
}

fn (u AuthUser) table_name() string {
	return 'users'
}

fn (u AuthUser) mail_address() mail.Address {
	return mail.Address{
		name:  u.name
		email: u.email
	}
}

fn create_auth_users(ctx context.Context) ! {
	schema.create(ctx, 'users', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.string('email').unique()
		table.timestamp('email_verified_at').nullable()
		table.string('password')
		table.remember_token()
		table.string('api_token').nullable()
		table.boolean('is_admin').default(false)
		table.timestamps()
	})!
}

struct LoginForm {
	email    string
	password string
	remember bool
}

fn (f &LoginForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.email, rule.required), rule.field(&f.password,
		rule.required))
}

struct Post {
	id      i64
	user_id i64
	draft   bool
}

fn update_post(post Post) auth.Ability[AuthUser] {
	return auth.ability[AuthUser](fn [post] (_ context.Context, u AuthUser) ! {
		if u.is_admin || u.id == post.user_id {
			return
		}
		return auth.deny('You do not own this post.')
	})
}

fn view_post(post Post) auth.Ability[AuthUser] {
	return auth.guest_ability[AuthUser](fn [post] (_ context.Context, found ?AuthUser) ! {
		u := found or { AuthUser{} }
		if post.draft && (found == none || u.id != post.user_id) {
			return auth.deny_as_not_found()
		}
	})
}

struct EditPost {
	title string
}

fn (f &EditPost) authorize(mut r web.Request) ! {
	auth.authorize[AuthUser](r, update_post(Post{ user_id: 1 }))!
}

fn (f &EditPost) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.title, rule.required))
}

struct PasswordForm {
	current_password string
	password         string
}

fn (f &PasswordForm) authorize(mut r web.Request) ! {
	auth.authenticated(r)!
}

fn (f &PasswordForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.current_password, rule.required, auth.current_password),
		rule.field(&f.password, rule.required))
}

fn auth_web_routes(mut route routing.Router, _ &config.Config) {
	route.get('/login', fn (mut r web.Request) web.Response {
		return web.text('Log in')
	}).name('login')
	route.post('/login', fn (mut r web.Request) web.Response {
		form := r.validate[LoginForm]() or { return web.fail(err) }
		auth.attempt(mut r, form.email, form.password, form.remember) or { return web.fail(err) }
		return auth.redirect_intended('/dashboard')
	})
	route.post('/login-or-register', fn (mut r web.Request) web.Response {
		form := r.validate_in[LoginForm]('login') or { return web.fail(err) }
		limit, key := rate.per_minute(1), 'login:' + form.email
		rate.check(r, key, limit) or {
			if err is rate.TooManyAttempts {
				return web.fail(web.InputError{
					...err.on('email', 'Too many login attempts.')
					bag: 'login'
				})
			}
			return web.fail(err)
		}
		auth.attempt(mut r, form.email, form.password, false) or {
			rate.hit(r, key, limit) or { return web.fail(err) }
			return web.fail(err)
		}
		return web.redirect('/dashboard')
	})
	mut limited := route.middleware(web.Middleware(middleware.Throttle{
		limit: rate.per_minute(2)
	}))
	limited.get('/limited', fn (mut r web.Request) web.Response {
		return web.text('ok')
	})
	route.post('/logout', fn (mut r web.Request) web.Response {
		auth.logout(mut r) or { return web.fail(err) }
		return web.redirect('/')
	})
	mut guests := route.middleware(web.Middleware(auth.RedirectIfAuthenticated{}))
	guests.get('/guests', fn (mut r web.Request) web.Response {
		return web.text('Hello, guest')
	})
	route.get('/whoami', fn (mut r web.Request) web.Response {
		u := auth.user[AuthUser](r) or { return web.text('guest') }
		return web.text(u.name)
	})
	route.post('/password', fn (mut r web.Request) web.Response {
		form := r.validate[PasswordForm]() or { return web.fail(err) }
		auth.update_password(mut r, form.password) or { return web.fail(err) }
		return web.text('updated')
	})
	route.post('/posts', fn (mut r web.Request) web.Response {
		r.validate[EditPost]() or { return web.fail(err) }
		return web.text('saved')
	})
	route.get('/posts/{owner}', fn (mut r web.Request) web.Response {
		post := Post{
			user_id: r.path_int('owner') or { 0 }
			draft:   r.has_query('draft')
		}
		auth.authorize[AuthUser](r, view_post(post)) or { return web.fail(err) }
		can_edit := auth.can[AuthUser](r, update_post(post)) or { return web.fail(err) }
		if can_edit {
			return web.text('view, edit')
		}
		return web.text('view')
	})
	route.post('/posts/{owner}/publish', fn (mut r web.Request) web.Response {
		post := Post{
			user_id: r.path_int('owner') or { 0 }
		}
		ctx := auth.with_user(r.ctx, AuthUser{
			id: post.user_id
		})
		auth.authorize[AuthUser](ctx, update_post(post)) or { return web.fail(err) }
		return web.text('published')
	})
	mut members := route.middleware(web.Middleware(auth.Authenticate{}))
	members.get('/dashboard', fn (mut r web.Request) web.Response {
		u := auth.user[AuthUser](r) or { return web.text('nobody') }
		return web.text('Hello, ${u.name}')
	}).name('dashboard')
	mut verified := members.middleware(web.Middleware(auth.RequireVerifiedEmail{}))
	verified.get('/billing', fn (mut r web.Request) web.Response {
		return web.text('billing')
	})
	members.get('/email/verify', fn (mut r web.Request) web.Response {
		return web.text('verify your email')
	}).name('verification.notice')
	members.get('/email/verify/{id}/{hash}', fn (mut r web.Request) web.Response {
		auth.verify_email[AuthUser](mut r) or {
			if err is auth.InvalidVerificationLink {
				return web.text("This link isn't yours. Ask for a new one.").with_status(403)
			}
			return web.fail(err)
		}
		return web.redirect('/billing')
	}).name('verification.verify')
	members.post('/email/verification-notification', fn (mut r web.Request) web.Response {
		u := auth.user[AuthUser](r) or { return web.abort(401) }
		auth.send_verification_link(r, u) or { return web.fail(err) }
		return web.back()
	})

	route.post('/forgot-password', fn (mut r web.Request) web.Response {
		body := r.bind[EmailBody]() or { return web.fail(err) }
		auth.send_reset_link[AuthUser](mut r, body.email) or { return web.fail(err) }
		return web.back()
	})
	route.post('/forgot-password/flaky', fn (mut r web.Request) web.Response {
		body := r.bind[EmailBody]() or { return web.fail(err) }
		auth.send_reset_link_with[AuthUser](mut r, body.email, fn (ctx context.Context, u AuthUser, link string) ! {
			if u.name == 'Broken' {
				return error('the mail provider is down')
			}
			mail.to(u).queue(ctx, auth.ResetPasswordEmail{
				url: link
			})!
		}) or { return web.fail(err) }
		return web.back()
	})
	route.get('/reset-password/{token}', fn (mut r web.Request) web.Response {
		return web.text('reset')
	}).name('password.reset')
	route.post('/reset-password', fn (mut r web.Request) web.Response {
		body := r.bind[ResetBody]() or { return web.fail(err) }
		u := auth.reset_password[AuthUser](mut r, body.email, body.token, body.password) or {
			return web.fail(err)
		}
		return web.text('reset ${u.name}')
	})
}

struct EmailBody {
	email string
}

struct ResetBody {
	email    string
	token    string
	password string
}

fn auth_options() laravel.Options {
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '0001_create_users_table'
				run:  create_auth_users
			},
		]
		routes:     laravel.Routes{
			web: auth_web_routes
		}
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << web.Middleware(auth.Session[AuthUser]{})
		}
		env:        {
			'APP_ENV': 'testing'
		}
	}
}

fn create_auth_user(c &Client, name string, email string, password string) AuthUser {
	hashed := hash.Hasher{
		rounds: 4
	}.make(password) or { panic(err) }
	mut u := AuthUser{
		name:     name
		email:    email
		password: hashed
	}
	model.create(c.context(), mut u) or { panic(err) }
	return u
}

fn test_users_log_in_and_return_to_their_intended_page() {
	c := new(auth_options(), refresh_database: true)
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.get('/dashboard').assert_redirect('/login')
	c.get_json('/dashboard').assert_unauthorized().assert_see('Unauthenticated.')
	c.with_header('Referer', '/login').post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'wrong'
	}).assert_redirect('/login').assert_invalid_message('email', 'These credentials do not match our records.')
	c.get('/whoami').assert_see('guest')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_redirect('/dashboard')
	c.get('/dashboard').assert_ok().assert_see('Hello, Taylor')
	c.get('/guests').assert_redirect('/dashboard')
	c.post('/logout', {}).assert_redirect('/')
	c.get('/whoami').assert_see('guest')
	c.get('/billing').assert_redirect('/login')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_redirect('/billing')
}

fn test_logging_in_gives_the_session_a_new_id() {
	c := new(auth_options(), refresh_database: true)
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	before := c.get('/login').cookie('laravel_session') or { panic('the login page didn\'t start a session') }
	after := c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).cookie('laravel_session') or { panic('none') }
	assert after.value != before.value, 'the session kept its ID across the login'
}

fn test_remembered_users_log_in_again_after_their_session_ends() {
	c := new(auth_options(), refresh_database: true)
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
		'remember': '1'
	}).assert_redirect('/dashboard')
	c.set_cookie('laravel_session', '')
	c.get('/whoami').assert_see('Taylor')
	// Logging out on one device ends the remember cookie on every device.
	stolen := c.get('/whoami').request.header_value('Cookie')
	c.post('/logout', {})
	remember := stolen.split('; ').filter(it.starts_with('remember_web=')).join('')
	c.new_browser().get('/whoami', headers: {
		'Cookie': remember
	}).assert_see('guest').assert_cookie_expired('remember_web')
}

fn test_updating_the_password_logs_out_other_devices() {
	laptop := new(auth_options(), refresh_database: true)
	create_auth_user(laptop, 'Taylor', 'taylor@laravel.com', 'secret')
	phone := laptop.new_browser()
	for device in [laptop, phone] {
		device.post('/login', {
			'email':    'taylor@laravel.com'
			'password': 'secret'
			'remember': '1'
		}).assert_redirect('/dashboard')
	}
	laptop.post('/password', {
		'current_password': 'wrong'
		'password':         'new-secret'
	}).assert_invalid_message('current_password', 'The password is incorrect.')
	laptop.post('/password', {
		'current_password': 'secret'
		'password':         'new-secret'
	}).assert_ok()
	laptop.get('/whoami').assert_see('Taylor')
	phone.get('/whoami').assert_see('guest')
	phone.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'new-secret'
	}).assert_redirect('/dashboard')
}

fn test_logging_in_rehashes_passwords_with_other_rounds() {
	c := new(auth_options(), refresh_database: true)
	hashed := hash.Hasher{
		rounds: 5
	}.make('secret')!
	mut u := AuthUser{
		name:     'Taylor'
		email:    'taylor@laravel.com'
		password: hashed
	}
	model.create(c.context(), mut u)!
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_redirect('/dashboard')
	fresh := model.find[AuthUser](c.context(), u.id)!
	assert fresh.password != hashed && fresh.password.starts_with('$2y$04$'), fresh.password
}

fn test_with_user_logs_a_user_in_for_code_outside_a_request() {
	c := new(auth_options(), refresh_database: true)
	u := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	ctx := auth.with_user(c.context(), u)
	assert auth.check(ctx)
	assert auth.id(ctx) == u.id.str()
	assert (auth.user[AuthUser](ctx) or { AuthUser{} }).name == 'Taylor'
	assert auth.id(c.context()) == ''
}

fn auth_api_routes(mut route routing.Router, _ &config.Config) {
	tokens := auth.via[AuthUser](fn (r &web.Request) !(AuthUser, bool) {
		token := r.bearer_token()
		if token == '' {
			return AuthUser{}, false
		}
		u := model.query[AuthUser]().where('api_token', '=', token).first(r) or {
			if db.is_not_found(err) {
				return AuthUser{}, false
			}
			return err
		}
		return u, true
	})
	mut g := route.middleware(web.Middleware(tokens))
	g.get('/me', fn (mut r web.Request) web.Response {
		u := auth.user[AuthUser](r) or { return web.text('nobody') }
		return web.text(u.name)
	})
	route.post('/validate', fn (mut r web.Request) web.Response {
		body := r.bind[LoginBody]() or { return web.fail(err) }
		u, ok := auth.validate[AuthUser](r, body.email, body.password) or { return web.fail(err) }
		if !ok {
			return web.abort(401)
		}
		return web.text(u.name)
	})
	g.post('/password/reset-link', fn (mut r web.Request) web.Response {
		u := auth.user[AuthUser](r) or { return web.abort(401) }
		auth.send_reset_link[AuthUser](mut r, u.email) or { return web.fail(err) }
		return web.text('sent')
	})
	g.post('/password/reset', fn (mut r web.Request) web.Response {
		body := r.bind[ResetBody]() or { return web.fail(err) }
		u := auth.reset_password[AuthUser](mut r, body.email, body.token, body.password) or {
			return web.fail(err)
		}
		return web.text('reset ${u.name}')
	})
	g.get('/email/verify/{id}/{hash}', fn (mut r web.Request) web.Response {
		u := auth.verify_email[AuthUser](mut r) or { return web.fail(err) }
		return web.text('verified ${u.name}')
	}).name('api.verification.verify')
	mut me := route.middleware(web.Middleware(tokens), middleware.Throttle{
		limit: rate.per_minute(1)
	})
	me.get('/limited-me', fn (mut r web.Request) web.Response {
		u := auth.user[AuthUser](r) or { return web.text('nobody') }
		return web.text(u.name)
	})
	g.post('/reconfirm', fn (mut r web.Request) web.Response {
		body := r.bind[LoginBody]() or { return web.fail(err) }
		current := auth.user[AuthUser](r) or { return web.abort(401) }
		u, ok := auth.validate[AuthUser](r, current.email, body.password) or {
			return web.fail(err)
		}
		if !ok {
			return web.abort(401)
		}
		return web.text(u.name)
	})
}

struct LoginBody {
	email    string
	password string
}

fn test_request_guards_authenticate_api_requests() {
	c := new(laravel.Options{
		...auth_options()
		routes: laravel.Routes{
			web: auth_web_routes
			api: auth_api_routes
		}
	}, refresh_database: true)
	u := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	db.table('users').where('id', '=', u.id).update(c.context(), {
		'api_token': db.Value('token-1')
	})!
	c.get_json("/api/me").assert_unauthorized()
	c.with_token('token-1').get_json('/api/me').assert_ok().assert_see('Taylor')
	c.acting_as(AuthUser{
		id:   9
		name: 'Abigail'
	}).get_json('/api/me').assert_ok().assert_see('Abigail')
}

fn api_client() &Client {
	return new(laravel.Options{
		...auth_options()
		routes: laravel.Routes{
			web: auth_web_routes
			api: auth_api_routes
		}
	}, refresh_database: true)
}

fn test_validate_works_without_a_session() {
	c := api_client()
	u := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	db.table('users').where('id', '=', u.id).update(c.context(), {
		'api_token': db.Value('token-1')
	})!
	c.post_json('/api/validate', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_ok().assert_see('Taylor')
	c.post_json('/api/validate', {
		'email':    'taylor@laravel.com'
		'password': 'wrong'
	}).assert_unauthorized()
	api := c.with_token('token-1')
	api.post_json('/api/reconfirm', {
		'password': 'secret'
	}).assert_ok().assert_see('Taylor')
	api.post_json('/api/reconfirm', {
		'password': 'wrong'
	}).assert_unauthorized()
}

fn test_forms_authorize_before_they_validate() {
	c := new(auth_options(), refresh_database: true)
	author := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	other := create_auth_user(c, 'Abigail', 'abigail@laravel.com', 'secret')
	c.post('/password', {}).assert_redirect('/login')
	c.acting_as(other).post_json('/posts', map[string]string{}).assert_forbidden().assert_json_path('message',
		'You do not own this post.')
	c.acting_as(author).post_json('/posts', map[string]string{}).assert_invalid('title')
	c.acting_as(author).post_json('/posts', {
		'title': 'Hello'
	}).assert_ok()
}

fn test_abilities_decide_for_users_and_guests() {
	c := new(auth_options(), refresh_database: true)
	author := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	other := create_auth_user(c, 'Abigail', 'abigail@laravel.com', 'secret')
	mut admin := create_auth_user(c, 'Admin', 'admin@laravel.com', 'secret')
	admin.is_admin = true
	own_posts := '/posts/${author.id}'

	c.get(own_posts).assert_ok().assert_see('view')
	c.get(own_posts + '?draft').assert_not_found()
	c.acting_as(other).get(own_posts + '?draft').assert_not_found()
	c.acting_as(other).get(own_posts).assert_ok().assert_dont_see('edit')
	c.acting_as(author).get(own_posts + '?draft').assert_ok().assert_see('view, edit')
	c.acting_as(admin).get(own_posts).assert_see('view, edit')

	guest_ok := auth.allows[AuthUser](c.context(), none, update_post(Post{}))!
	assert !guest_ok, 'a guest may update a post'
	failing := auth.ability[AuthUser](fn (_ context.Context, _ AuthUser) ! {
		return error('the database is down')
	})
	if ok := auth.allows[AuthUser](c.context(), author, failing) {
		assert false, 'a failing ability allowed the action (${ok}) without its error'
	}
	querying := auth.ability[AuthUser](fn (ctx context.Context, u AuthUser) ! {
		exists := db.table('users').where('id', '=', u.id).exists(ctx)!
		return auth.allow(exists)
	})
	assert auth.allows[AuthUser](c.context(), author, querying)!
}

struct Team {
	owner_id i64
}

fn test_authorize_for_checks_any_subject() {
	manage := auth.ability[Team](fn (_ context.Context, tm Team) ! {
		if tm.owner_id == 1 {
			return
		}
		return auth.deny('only the owner can manage the team')
	})
	ctx := context.background()
	auth.authorize_for[Team](ctx, Team{ owner_id: 1 }, manage)!
	auth.authorize_for[Team](ctx, Team{ owner_id: 2 }, manage) or {
		assert web.status_of(err) == 403, err.msg()
	}
	auth.authorize_for[Team](ctx, none, manage) or { assert web.status_of(err) == 403, err.msg() }
}

fn test_with_user_logs_its_user_in_inside_a_request() {
	c := new(auth_options(), refresh_database: true)
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	author := create_auth_user(c, 'Abigail', 'abigail@laravel.com', 'secret')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_redirect('/dashboard')
	c.post('/posts/${author.id}/publish', {}).assert_ok().assert_see('published')
	c.get('/whoami').assert_see('Taylor')
}

fn test_a_user_who_fails_to_load_fails_the_request_rather_than_becoming_a_guest() {
	c := new(auth_options(), refresh_database: true)
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_redirect('/dashboard')
	schema.drop(c.context(), 'users')!
	c.get('/whoami').assert_status(500).assert_dont_see('guest')
}

fn test_database_sessions_record_the_user_and_end_with_a_password_change() {
	base := auth_options()
	mut migrations := base.migrations.clone()
	migrations << db.Migration{
		name: '0002_create_sessions_table'
		run:  fn (ctx context.Context) ! {
			session.create_table(ctx, 'sessions')!
		}
	}
	laptop := new(laravel.Options{
		...base
		migrations: migrations
	}, refresh_database: true, env: {
		'SESSION_DRIVER': 'database'
	})
	u := create_auth_user(laptop, 'Taylor', 'taylor@laravel.com', 'secret')
	phone, guest := laptop.new_browser(), laptop.new_browser()
	for device in [laptop, phone] {
		device.post('/login', {
			'email':    'taylor@laravel.com'
			'password': 'secret'
		}).assert_redirect('/dashboard')
	}
	guest.get('/whoami').assert_see('guest')

	assert db.table('sessions').where('user_id', '=', u.id).count(laptop.context())! == 2, 'the laptop\'s and the phone\'s sessions record the user'
	laptop.post('/password', {
		'current_password': 'secret'
		'password':         'new-secret'
	}).assert_ok()
	assert db.table('sessions').where('user_id', '=', u.id).count(laptop.context())! == 1, 'only the laptop\'s session is left'
	assert db.table('sessions').where_null('user_id').count(laptop.context())! == 1, 'the guest\'s session is left'
	laptop.get('/whoami').assert_see('Taylor')
}

struct FailingRememberUsers {
	base auth.ModelUsers[AuthUser]
}

fn (u FailingRememberUsers) find(ctx context.Context, id string) !(AuthUser, bool) {
	return u.base.find(ctx, id)!
}

fn (u FailingRememberUsers) find_for_login(ctx context.Context, login string) !(AuthUser, bool) {
	return u.base.find_for_login(ctx, login)!
}

fn (u FailingRememberUsers) update_password(ctx context.Context, mut user AuthUser, hashed string) ! {
	u.base.update_password(ctx, mut user, hashed)!
}

fn (u FailingRememberUsers) update_remember_token(_ context.Context, mut _ AuthUser, _ string) ! {
	return error('cannot save remember token')
}

fn test_remember_token_write_failure_leaves_the_guest_signed_out() {
	c := new(laravel.Options{
		...auth_options()
		users: [laravel.users[AuthUser](FailingRememberUsers{})]
	}, refresh_database: true)
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
		'remember': '1'
	}).assert_status(500)
	c.get('/whoami').assert_ok().assert_see('guest')
}

// ActiveUsers leaves out suspended users.
struct ActiveUsers {
	base auth.ModelUsers[AuthUser]
}

fn (u ActiveUsers) find(ctx context.Context, id string) !(AuthUser, bool) {
	found, ok := u.base.find(ctx, id)!
	return found, ok && found.name != 'Suspended'
}

fn (u ActiveUsers) find_for_login(ctx context.Context, login string) !(AuthUser, bool) {
	found, ok := u.base.find_for_login(ctx, login)!
	return found, ok && found.name != 'Suspended'
}

fn (u ActiveUsers) update_password(ctx context.Context, mut user AuthUser, hashed string) ! {
	u.base.update_password(ctx, mut user, hashed)!
}

fn (u ActiveUsers) update_remember_token(ctx context.Context, mut user AuthUser, token string) ! {
	u.base.update_remember_token(ctx, mut user, token)!
}

fn test_every_route_finds_users_with_the_applications_users() {
	c := new(laravel.Options{
		...auth_options()
		routes: laravel.Routes{
			web: auth_web_routes
			api: auth_api_routes
		}
		users:  [laravel.users[AuthUser](ActiveUsers{})]
	}, refresh_database: true)
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	create_auth_user(c, 'Suspended', 'suspended@laravel.com', 'secret')

	// The session's logins...
	c.post('/login', {
		'email':    'suspended@laravel.com'
		'password': 'secret'
	}).assert_invalid_message('email', 'These credentials do not match our records.')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_redirect('/dashboard')
	// ...and a route without one.
	c.post_json('/api/validate', {
		'email':    'suspended@laravel.com'
		'password': 'secret'
	}).assert_unauthorized()
}

fn test_two_users_for_one_user_type_stop_the_application_from_starting() {
	laravel.new(laravel.Options{
		...auth_options()
		testing: true
		users:   [laravel.users[AuthUser](ActiveUsers{}), laravel.users[AuthUser](auth.ModelUsers[AuthUser]{})]
	}) or {
		assert err.msg().contains('laravel: Options.users has two for laraveltest.AuthUser, users[0] and users[1]: keep one'), err.msg()
		return
	}
	assert false, 'the application started'
}

fn test_a_login_forms_errors_stay_in_its_bag() {
	c := new(auth_options(), refresh_database: true)
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	wrong := {
		'email':    'taylor@laravel.com'
		'password': 'wrong'
	}
	c.post('/login-or-register', wrong).assert_invalid_message_in('login', 'email', 'These credentials do not match our records.').assert_valid()
	c.post('/login-or-register', wrong).assert_invalid_message_in('login', 'email', 'Too many login attempts.').assert_valid()
}

fn test_unverified_users_verify_their_email_before_billing() {
	c := new(auth_options(), refresh_database: true)
	u := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.get('/billing').assert_redirect('/login')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	}).assert_redirect('/billing')
	c.get('/billing').assert_redirect('/email/verify')
	c.get_json('/billing').assert_forbidden().assert_json_path('message', 'Your email address is not verified.')
	db.table('users').where('id', '=', u.id).update(c.context(), {
		'email_verified_at': db.Value(time.now())
	})!
	c.get('/billing').assert_ok().assert_see('billing')
}

// reset_links returns the links of the reset emails the application sent.
fn reset_links(fake &mailtest.Fake) []string {
	return fake.queued[auth.ResetPasswordEmail]().map(it.mailable.url)
}

// verification_links returns the links of the verification emails the
// application sent.
fn verification_links(fake &mailtest.Fake) []string {
	return fake.queued[auth.VerificationEmail]().map(it.mailable.url)
}

// token_of is a reset link's token, from its path.
fn token_of(link string) string {
	return link.all_after('/reset-password/').all_before('?')
}

// assert_link_email checks that a built-in email went to Taylor, with its
// button and its link in both bodies.
fn assert_link_email(email &mail.Email, subject string, button string, link string) {
	escaped := link.replace('&', '&amp;')
	assert email.has_to('taylor@laravel.com') && email.subject == subject, 'the email went to ${email.to} with the subject ${email.subject}'
	for want in [button, 'href="${escaped}"', 'Laravel account', 'This link expires in 60 minutes.'] {
		assert email.html.contains(want), 'the HTML lacks ${want}:\n${email.html}'
	}
	assert email.text.contains(link), 'the text lacks the link ${link}:\n${email.text}'
}

fn auth_mail_client() (&Client, &mailtest.Fake) {
	c := new(laravel.Options{
		...auth_options()
		routes: laravel.Routes{
			web: auth_web_routes
			api: auth_api_routes
		}
	}, refresh_database: true)
	return c, mailtest.new(c.context())
}

fn test_password_reset_links_work_once() {
	c, fake := auth_mail_client()
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')

	c.post('/forgot-password', {
		'email': 'nobody@laravel.com'
	}).assert_redirect('/')
	c.post('/forgot-password', {
		'email': 'taylor@laravel.com'
	})
	c.post('/forgot-password', {
		'email': 'taylor@laravel.com'
	})
	links := reset_links(fake)
	assert links.len == 1, 'sent ${links.len} links, want one: no user has the first email, and the third request is within a minute'
	link := links[0]
	token := token_of(link)
	assert link.starts_with('http://localhost/reset-password/') && link.ends_with('?email=taylor%40laravel.com') && token != '', 'the link ${link} lacks the token or the email'
	assert_link_email(fake.queued[auth.ResetPasswordEmail]()[0].email.email, 'Reset your password', 'Reset password',
		link)

	c.post('/reset-password', {
		'email':    'taylor@laravel.com'
		'token':    'wrong'
		'password': 'new-secret'
	}).assert_invalid_message('email', 'This password reset token is invalid.')
	c.post('/reset-password', {
		'email':    'abigail@laravel.com'
		'token':    token
		'password': 'new-secret'
	}).assert_invalid('email')
	c.post('/reset-password', {
		'email':    'taylor@laravel.com'
		'token':    token
		'password': 'new-secret'
	}).assert_ok().assert_see('reset Taylor')
	c.post('/reset-password', {
		'email':    'taylor@laravel.com'
		'token':    token
		'password': 'other'
	}).assert_invalid('email')

	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'new-secret'
	}).assert_redirect('/dashboard')
}

fn test_a_reset_link_is_sent_again_after_a_minute() {
	c, fake := auth_mail_client()
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.freeze()
	c.post('/forgot-password', {
		'email': 'taylor@laravel.com'
	})
	c.travel(59 * time.second)
	c.post('/forgot-password', {
		'email': 'taylor@laravel.com'
	})
	assert reset_links(fake).len == 1
	c.travel(time.second)
	c.post('/forgot-password', {
		'email': 'taylor@laravel.com'
	})
	links := reset_links(fake)
	assert links.len == 2, 'sent ${links.len} links, want a second one a minute after the first'
	// The new link replaces the old one.
	c.post('/reset-password', {
		'email':    'taylor@laravel.com'
		'token':    token_of(links[0])
		'password': 'new-secret'
	}).assert_invalid('email')
	c.post('/reset-password', {
		'email':    'taylor@laravel.com'
		'token':    token_of(links[1])
		'password': 'new-secret'
	}).assert_ok()
}

fn test_a_reset_link_stops_working_after_an_hour() {
	c, fake := auth_mail_client()
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.freeze()
	c.post('/forgot-password', {
		'email': 'taylor@laravel.com'
	})
	c.travel(time.hour + time.second)
	c.post('/reset-password', {
		'email':    'taylor@laravel.com'
		'token':    token_of(reset_links(fake)[0])
		'password': 'new-secret'
	}).assert_invalid_message('email', 'This password reset token is invalid.')
}

fn test_concurrent_resets_with_one_token_let_one_win() {
	c, fake := auth_mail_client()
	u := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.new_browser().post('/forgot-password', {
		'email': 'taylor@laravel.com'
	})
	token := token_of(reset_links(fake)[0])

	passwords := ['first-secret', 'second-secret']
	browsers := [c.new_browser(), c.new_browser()]
	mut statuses := []int{len: passwords.len}
	mut threads := []thread int{}
	for i, password in passwords {
		browser := browsers[i]
		threads << spawn fn [browser, token, password] () int {
			return browser.post('/reset-password', {
				'email':    'taylor@laravel.com'
				'token':    token
				'password': password
			}).status()
		}()
	}
	for i, t in threads {
		statuses[i] = t.wait()
	}

	mut winners := []string{}
	for i, status in statuses {
		if status == 200 {
			winners << passwords[i]
		}
	}
	assert winners.len == 1, '${winners.len} resets succeeded with statuses ${statuses}, want exactly one'
	stored := model.find[AuthUser](c.context(), u.id)!
	for password in passwords {
		assert hash.check(password, stored.password) == (password == winners[0]), "the stored password is ${password}'s, want the winner's, ${winners[0]}"
	}
}

fn test_a_reset_link_that_fails_to_send_is_forgotten() {
	c, fake := auth_mail_client()
	create_auth_user(c, 'Broken', 'broken@laravel.com', 'secret')

	c.post('/forgot-password/flaky', {
		'email': 'broken@laravel.com'
	}).assert_status(500)
	db.table('users').where('email', '=', 'broken@laravel.com').update(c.context(), {
		'name': db.Value('Fixed')
	})!
	c.post('/forgot-password/flaky', {
		'email': 'broken@laravel.com'
	})

	links := reset_links(fake)
	assert links.len == 1, "sent ${links.len} links, want one: a failed send doesn't start the resend window"
}

fn test_users_verify_their_email_from_the_link() {
	c, fake := auth_mail_client()
	u := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	})

	c.get('/billing').assert_redirect('/email/verify')
	c.get_json('/billing').assert_forbidden().assert_json_path('message', 'Your email address is not verified.')
	c.post('/email/verification-notification', {})
	links := verification_links(fake)
	assert links.len == 1, 'sent ${links.len} verification links, want one'
	link := links[0]
	want := 'http://localhost/email/verify/${u.id}/'
	assert link.starts_with(want), "the link ${link} doesn't start with ${want}"
	assert_link_email(fake.queued[auth.VerificationEmail]()[0].email.email, 'Verify your email address',
		'Verify email address', link)
	path := link.all_after('http://localhost')

	c.get(path.replace_once('signature=', 'signature=0')).assert_forbidden()
	other := create_auth_user(c, 'Abigail', 'abigail@laravel.com', 'secret')
	c.acting_as(other).get(path).assert_forbidden().assert_see("This link isn't yours.")
	db.table('users').where('id', '=', u.id).update(c.context(), {
		'email': db.Value('otwell@laravel.com')
	})!
	c.get(path).assert_forbidden().assert_see("This link isn't yours.")
	db.table('users').where('id', '=', u.id).update(c.context(), {
		'email': db.Value('taylor@laravel.com')
	})!

	c.get(path).assert_redirect('/billing')
	c.get('/billing').assert_ok()
	c.assert_database_missing('users', {
		'id':                db.Value(u.id)
		'email_verified_at': db.null
	})
	// A verified user is sent no link.
	c.post('/email/verification-notification', {})
	assert verification_links(fake).len == 1
}

fn test_a_verification_link_expires_after_an_hour() {
	c, fake := auth_mail_client()
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	})
	c.freeze()
	c.post('/email/verification-notification', {})
	c.travel(time.hour + time.second)
	path := verification_links(fake)[0].all_after('http://localhost')
	c.get(path).assert_forbidden().assert_see('This link has expired.')
}

fn test_request_guard_routes_reset_passwords_and_verify_emails() {
	c, fake := auth_mail_client()
	u := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	db.table('users').where('id', '=', u.id).update(c.context(), {
		'api_token': db.Value('token-1')
	})!
	api := c.with_token('token-1')

	api.post_json('/api/password/reset-link', map[string]string{}).assert_ok().assert_see('sent')
	links := reset_links(fake)
	assert links.len == 1, 'sent ${links.len} reset links, want one'
	api.post_json('/api/password/reset', {
		'email':    'taylor@laravel.com'
		'token':    token_of(links[0])
		'password': 'new-secret'
	}).assert_ok().assert_see('reset Taylor')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'new-secret'
	}).assert_redirect('/dashboard')

	verify := urls.temporary_signed_route(c.context(), 'api.verification.verify', time.hour, {
		'id':   u.id.str()
		'hash': sha1.hexhash(u.email)
	})!
	api.get_json(verify.all_after('http://localhost')).assert_ok().assert_see('verified Taylor')
	c.assert_database_missing('users', {
		'id':                db.Value(u.id)
		'email_verified_at': db.null
	})
}

fn test_users_the_application_leaves_out_are_sent_no_reset_link() {
	c := new(laravel.Options{
		...auth_options()
		routes: laravel.Routes{
			web: auth_web_routes
			api: auth_api_routes
		}
		users:  [laravel.users[AuthUser](ActiveUsers{})]
	}, refresh_database: true)
	fake := mailtest.new(c.context())
	suspended := create_auth_user(c, 'Suspended', 'suspended@laravel.com', 'secret')
	db.table('users').where('id', '=', suspended.id).update(c.context(), {
		'api_token': db.Value('token-2')
	})!
	c.with_token('token-2').post_json('/api/password/reset-link', map[string]string{}).assert_ok().assert_see('sent')
	c.post('/forgot-password', {
		'email': 'suspended@laravel.com'
	})
	assert reset_links(fake).len == 0, "sent a reset link to a user the application's Users leave out"
}

fn test_throttles_count_each_user_rather_than_their_address() {
	c, _ := auth_mail_client()
	taylor := create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	abigail := create_auth_user(c, 'Abigail', 'abigail@laravel.com', 'secret')

	c.acting_as(taylor).get('/limited').assert_ok()
	c.acting_as(taylor).get('/limited').assert_ok()
	c.acting_as(taylor).get('/limited').assert_status(429)
	c.acting_as(abigail).get('/limited').assert_ok()
	c.get('/limited').assert_ok()

	// The request guard runs first, so the API throttle counts the user.
	db.table('users').where('id', '=', taylor.id).update(c.context(), {
		'api_token': db.Value('token-1')
	})!
	api := c.with_header('Authorization', 'Bearer token-1')
	api.get_json('/api/limited-me').assert_ok()
	api.request('GET', '/api/limited-me',
		ip:      '203.0.113.9'
		headers: {
			'Accept': 'application/json'
		}
	).assert_status(429)
	c.acting_as(abigail).get_json('/api/limited-me').assert_ok()
}

fn test_auth_pages_need_the_parameters_their_links_fill() {
	laravel.new(laravel.Options{
		...auth_options()
		testing: true
		routes:  laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/reset-password', page_text).name('password.reset')
				route.get('/email/verify/{id}', page_text).name('verification.verify')
			}
		}
	}) or {
		for want in [
			"the route named password.reset is /reset-password, so password reset links can't fill its {token} parameter: give it a path such as /reset-password/{token}",
			"the route named verification.verify is /email/verify/{id}, so verification links can't fill its {hash} parameter: give it a path such as /verify-email/{id}/{hash}",
		] {
			assert err.msg().contains(want), err.msg()
		}
		laravel.new(laravel.Options{
			...auth_options()
			testing: true
			routes:  laravel.Routes{
				web: fn (mut route routing.Router, _ &config.Config) {
					route.get('/reset-password/{token?}', page_text).name('password.reset')
					route.get('/verify/{id}/{hash:email}', page_text).name('verification.verify')
				}
			}
		}) or { assert false, 'the application failed to start with pages that have every parameter: ${err.msg()}' }
		return
	}
	assert false, 'the application started'
}

fn page_text(mut r web.Request) web.Response {
	return web.text('page')
}

fn test_applications_replace_the_built_in_emails_with_their_own_views() {
	c := new(laravel.Options{
		...auth_options()
		views: {
			'vendor/laravel/auth/reset-password.html': '{% extends "laravel::mail.message" %}{% block content %}<p>Hi! <a href="{{ url }}">Pick a new password</a> within {{ minutes }} minutes.</p>{% endblock %}'
		}
	}, refresh_database: true)
	fake := mailtest.new(c.context())
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')

	c.post('/forgot-password', {
		'email': 'taylor@laravel.com'
	})

	sent := fake.queued[auth.ResetPasswordEmail]()
	assert sent.len == 1, 'queued ${sent.len} reset emails, want one'
	link := sent[0].mailable.url.replace('&', '&amp;')
	html := sent[0].email.email.html
	assert html.contains('<a href="${link}">Pick a new password</a> within 60 minutes.') && !html.contains('Reset password'), "the reset email doesn't use the application's view:\n${html}"
	assert sent[0].email.email.subject == 'Reset your password'
}

fn test_verifying_needs_users_that_store_the_verification() {
	c := new(laravel.Options{
		...auth_options()
		users: [laravel.users[AuthUser](ActiveUsers{})]
	}, refresh_database: true)
	fake := mailtest.new(c.context())
	create_auth_user(c, 'Taylor', 'taylor@laravel.com', 'secret')
	c.post('/login', {
		'email':    'taylor@laravel.com'
		'password': 'secret'
	})
	c.post('/email/verification-notification', {})
	path := verification_links(fake)[0].all_after('http://localhost')
	c.get(path).assert_status(500)
	c.get('/billing').assert_redirect('/email/verify')
}
