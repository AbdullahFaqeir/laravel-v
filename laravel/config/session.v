module config

import time
import laravel.cookie
import laravel.lottery

// Session holds the session settings, as the Go port's config.Session.
pub struct Session {
pub mut:
	// driver is the session store, from SESSION_DRIVER: cookie, file,
	// database or memory.
	driver string = 'cookie'
	// connection is the database connection of the database driver, from
	// SESSION_CONNECTION; empty is the default one.
	connection string
	// table is the database driver's table, from SESSION_TABLE.
	table string = 'sessions'
	// lottery is the chance that a request sweeps sessions idle longer
	// than lifetime from stores that don't expire them, 2 in 100.
	lottery lottery.Lottery = lottery.odds(2, 100)
	// lifetime is how long an idle session lasts, from SESSION_LIFETIME
	// in minutes.
	lifetime time.Duration = 120 * time.minute
	// expire_on_close ends the session when the browser closes, from
	// SESSION_EXPIRE_ON_CLOSE.
	expire_on_close bool
	// encrypt encrypts what the store keeps, from SESSION_ENCRYPT; the
	// cookie driver always encrypts.
	encrypt bool
	// cookie is the session cookie's name, from SESSION_COOKIE, by default
	// made from the application's name, such as laravel_session.
	cookie string = 'laravel_session'
	// path, domain, secure, http_only and same_site are the cookie's
	// attributes, from SESSION_PATH, SESSION_DOMAIN,
	// SESSION_SECURE_COOKIE, SESSION_HTTP_ONLY and SESSION_SAME_SITE (lax,
	// strict or none). Other cookies take them when they set none.
	path      string = '/'
	domain    string
	secure    Secure
	http_only bool            = true
	same_site cookie.SameSite = .lax
}

// Secure says when a cookie carries the Secure attribute.
pub enum Secure {
	// auto sets it when the request came over HTTPS.
	auto
	// always sets it.
	always
	// never leaves it out.
	never
}

fn session_from_env(mut env Env, name string) Session {
	return Session{
		driver:          env.string('SESSION_DRIVER', 'cookie').to_lower()
		connection:      env.string('SESSION_CONNECTION', '')
		table:           env.string('SESSION_TABLE', 'sessions')
		lottery:         lottery.odds(2, 100)
		lifetime:        env.value('SESSION_LIFETIME', 120, parse_count) * time.minute
		expire_on_close: env.bool('SESSION_EXPIRE_ON_CLOSE', false)
		encrypt:         env.bool('SESSION_ENCRYPT', false)
		cookie:          env.string('SESSION_COOKIE', slug(name) + '_session')
		path:            env.string('SESSION_PATH', '/')
		domain:          env.string('SESSION_DOMAIN', '')
		secure:          env.value('SESSION_SECURE_COOKIE', Secure.auto, parse_secure)
		http_only:       env.bool('SESSION_HTTP_ONLY', true)
		same_site:       env.value('SESSION_SAME_SITE', cookie.SameSite.lax, parse_same_site)
	}
}

fn parse_bool(value string) !bool {
	return match value.to_lower() {
		'true', '1', 'on', 'yes', '(true)' { true }
		'false', '0', 'off', 'no', '(false)' { false }
		else { error("isn't true or false") }
	}
}

fn parse_secure(value string) !Secure {
	return if parse_bool(value)! { Secure.always } else { Secure.never }
}

fn parse_same_site(value string) !cookie.SameSite {
	return match value.to_lower() {
		'lax' { cookie.SameSite.lax }
		'strict' { cookie.SameSite.strict }
		'none' { cookie.SameSite.none_mode }
		else { error("isn't lax, strict, or none") }
	}
}

// slug returns a name's ASCII letters and digits in lower case, with each
// run of other characters as one underscore: "My App" is "my_app".
pub fn slug(name string) string {
	mut words := []string{}
	mut word := []u8{}
	for r in name.runes() {
		if r > 0x7f {
			continue
		}
		c := u8(r)
		if c.is_letter() || c.is_digit() {
			word << if c >= `A` && c <= `Z` { c + 32 } else { c }
		} else if word.len > 0 {
			words << word.bytestr()
			word = []u8{}
		}
	}
	if word.len > 0 {
		words << word.bytestr()
	}
	return words.join('_')
}
