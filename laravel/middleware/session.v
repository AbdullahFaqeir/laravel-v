module middleware

import json2
import time
import laravel.config
import laravel.cookie
import laravel.crypt
import laravel.date
import laravel.foundation
import laravel.session
import laravel.web

// StartSession loads the visitor's session before the route runs and
// saves it after, as the Go port's StartSession: in the encrypted session
// cookie when it has no store, or in the store, with only the ID in the
// cookie. GET pages the route serves become the session's previous URL.
pub struct StartSession {
pub:
	store ?session.Store
}

pub fn (m StartSession) handle(mut r web.Request, next web.Next) web.Response {
	cfg := session_settings(r)
	mut driver := m.driver(r, cfg) or { return web.fail(err) }
	sent := r.cookie_value(cfg.cookie)
	mut s := driver.load(mut r, sent, cfg) or { return web.fail(err) }
	r.set_session(s)
	remember := r.method == 'GET' && r.route().uri != '' && !r.is_ajax() && !r.is_prefetch()
	url := r.full_url()
	res := next(mut r)
	if remember {
		s.set_previous_url(url)
	}
	s.age_flash()
	value := driver.save(mut r, mut s, cfg) or { return web.fail(err) }
	mut c := lasting_as_session(cfg, cfg.cookie, value)
	c.http_only = cfg.http_only
	return res.with_cookie(c)
}

fn session_settings(r &web.Request) config.Session {
	app := foundation.app_from(r) or { return config.Session{} }
	return app.config.session
}

// lasting_as_session returns a cookie that lasts the session's lifetime, or
// until the browser closes when sessions expire on close.
fn lasting_as_session(cfg config.Session, name string, value string) cookie.Cookie {
	mut c := cookie.Cookie{
		name:  name
		value: value
	}
	if !cfg.expire_on_close {
		c.max_age = int(i64(cfg.lifetime) / i64(time.second))
	}
	return c
}

// SessionDriver loads and saves a request's session.
interface SessionDriver {
mut:
	load(mut r web.Request, value string, cfg config.Session) !&session.Session
	save(mut r web.Request, mut s session.Session, cfg config.Session) !string
}

fn (m StartSession) driver(r &web.Request, cfg config.Session) !SessionDriver {
	store := m.store or {
		encrypts, runs := encrypts_cookie(r, cfg.cookie)
		if cfg.driver != 'cookie' {
			return error('middleware: SESSION_DRIVER is "${cfg.driver}", but this StartSession has no store, so it would keep sessions in cookies: give it a store, or keep the StartSession that the web middleware group starts with')
		}
		if !runs {
			return error('middleware: the cookie session driver requires the EncryptCookies middleware')
		}
		if !encrypts {
			return error('middleware: the cookie session driver requires the ${cfg.cookie} cookie to be encrypted: remove it from EncryptCookies.except')
		}
		return SessionDriver(&CookieDriver{})
	}
	if !cfg.encrypt {
		return SessionDriver(&StoreDriver{
			store: store
		})
	}
	encrypter := crypt.from(r)!
	return SessionDriver(&StoreDriver{
		store:     store
		encrypter: encrypter
	})
}

// CookieDriver keeps the whole session in the session cookie, which
// EncryptCookies encrypts.
struct CookieDriver {}

fn (mut d CookieDriver) load(mut r web.Request, value string, _ config.Session) !&session.Session {
	payload := json2.decode[json2.Any](value) or { return session.new('', '') }
	m := if payload is map[string]json2.Any { payload } else { map[string]json2.Any{} }
	expires := (m['expires'] or { json2.Any(0) }).i64()
	if expires <= date.now(r).unix() {
		return session.new('', '')
	}
	id := (m['id'] or { json2.Any('') }).str()
	inner := m['session'] or { json2.Any(json2.null) }
	return session.new(id, if inner is json2.Null { '' } else { inner.json_str() })
}

fn (mut d CookieDriver) save(mut r web.Request, mut s session.Session, cfg config.Session) !string {
	expires := date.now(r).unix() + i64(cfg.lifetime) / i64(time.second)
	return '{"id":${json2.Any(s.id()).json_str()},"session":${s.encode()},"expires":${expires}}'
}

// StoreDriver keeps the session in a store, and its ID in the cookie.
struct StoreDriver {
mut:
	store     session.Store
	encrypter ?&crypt.Encrypter
	found     string
}

fn (mut d StoreDriver) load(mut r web.Request, id string, cfg config.Session) !&session.Session {
	if !session.valid_id(id) {
		return session.new('', '')
	}
	mut stored := d.store.read(r, id)!
	if stored != '' {
		d.found = id
	}
	mut store := d.store
	if mut store is session.GarbageCollector {
		if cfg.lottery.draw(r) {
			store.collect_garbage(r) or { web.report(r, err) }
		}
	}
	if e := d.encrypter {
		stored = e.decrypt_string(stored) or { '' }
	}
	return session.new(id, stored)
}

fn (mut d StoreDriver) save(mut r web.Request, mut s session.Session, _ config.Session) !string {
	for id in s.destroyed() {
		d.store.destroy(r, id)!
	}
	user_id := s.others_destroyed()
	if user_id != '' {
		mut store := d.store
		if mut store is session.UserSessions {
			store.destroy_others(r, user_id, s.id())!
		}
	}
	mut payload := s.encode()
	if e := d.encrypter {
		payload = e.encrypt_string(payload)
	}
	agent := r.user_agent()
	w := session.Write{
		existing:   d.found != '' && d.found == s.id()
		ip:         r.ip
		user_agent: agent.runes()[..if agent.runes().len < 500 { agent.runes().len } else { 500 }].string()
		user_id:    session.value[string](mut s, session.user_id_key) or { '' }
	}
	d.store.write(r, s.id(), payload, w)!
	return s.id()
}
