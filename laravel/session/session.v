// Module session keeps a visitor's data between requests, as the Go port's
// session package: values under dot paths, flash data that lasts one more
// request, the CSRF token, and stores that keep the encoded session.
module session

import crypto.rand
import json2
import sync
import laravel.validation

const id_length = 40
const old_input_key = '_old_input'
const errors_key = 'errors'
const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'

// user_id_key holds the ID of the user the web guard logged in.
pub const user_id_key = '_auth.web.id'

// default_bag is the name of the error bag forms use unless they name
// one.
pub const default_bag = 'default'

// Session is one visitor's session. It is safe to share between threads.
@[heap]
pub struct Session {
mut:
	mu        &sync.Mutex = sync.new_mutex()
	id        string
	destroyed []string
	payload   Payload
	others_of string
}

// Payload is what a store keeps, as JSON.
pub struct Payload {
pub mut:
	token        string
	data         map[string]json2.Any
	flash_new    []string
	flash_old    []string
	previous_url string
}

// new returns the session of an ID and what its store kept, which may be
// empty. An ID the framework couldn't have made is replaced with a new one,
// and a payload that doesn't decode starts empty.
pub fn new(id string, encoded string) &Session {
	mut s := &Session{
		id: if valid_id(id) { id } else { new_id() }
	}
	s.payload = decode_payload(encoded)
	if s.payload.token == '' {
		s.payload.token = random(id_length)
	}
	return s
}

fn decode_payload(encoded string) Payload {
	if encoded == '' {
		return Payload{}
	}
	raw := json2.decode[json2.Any](encoded) or { return Payload{} }
	if raw !is map[string]json2.Any {
		return Payload{}
	}
	m := raw.as_map()
	mut p := Payload{}
	if t := m['token'] {
		if t is string {
			p.token = t
		}
	}
	if d := m['data'] {
		if d is map[string]json2.Any {
			p.data = d.clone()
		}
	}
	p.flash_new = strings_of(m['flash_new'] or { json2.Any(json2.null) })
	p.flash_old = strings_of(m['flash_old'] or { json2.Any(json2.null) })
	if u := m['previous_url'] {
		if u is string {
			p.previous_url = u
		}
	}
	return p
}

fn strings_of(v json2.Any) []string {
	if v is []json2.Any {
		return v.filter(it is string).map(it.str())
	}
	return []string{}
}

// encode returns the session as its store keeps it: JSON.
pub fn (mut s Session) encode() string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut m := map[string]json2.Any{}
	m['token'] = s.payload.token
	m['data'] = json2.Any(s.payload.data.clone())
	m['flash_new'] = json2.Any(s.payload.flash_new.map(json2.Any(it)))
	m['flash_old'] = json2.Any(s.payload.flash_old.map(json2.Any(it)))
	m['previous_url'] = s.payload.previous_url
	return json2.Any(m).json_str()
}

// new_id returns a new random session ID.
pub fn new_id() string {
	return random(id_length)
}

// valid_id reports whether an ID is one the framework could have made: 40
// ASCII letters and digits.
pub fn valid_id(id string) bool {
	return id.len == id_length && id.bytes().all(it.is_letter() || it.is_digit())
}

fn random(length int) string {
	mut text := []u8{cap: length}
	for text.len < length {
		buffer := rand.bytes(length) or { panic(err) }
		for b in buffer {
			if b < 248 && text.len < length {
				text << alphabet[int(b) % alphabet.len]
			}
		}
	}
	return text.bytestr()
}

// id returns the session's ID.
pub fn (mut s Session) id() string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.id
}

// get returns a copy of the value at a dot path, such as cart.items, or
// none when there is none.
pub fn (mut s Session) get(key string) ?json2.Any {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	v := dot_get(json2.Any(s.payload.data), key)?
	return copy(v)
}

// value returns the value at a dot path as T, converted through JSON, or
// none when it is missing or doesn't convert.
pub fn value[T](mut s Session, key string) ?T {
	v := s.get(key)?
	return decode_value[T](v)
}

fn decode_value[T](v json2.Any) ?T {
	if v is json2.Null {
		return none
	}
	return json2.decode[T](v.json_str()) or { return none }
}

// has reports whether the session holds a value other than null at key.
pub fn (mut s Session) has(key string) bool {
	v := s.get(key) or { return false }
	return v !is json2.Null
}

// exists reports whether the session has key at all, even as null.
pub fn (mut s Session) exists(key string) bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	_ := dot_get(json2.Any(s.payload.data), key) or { return false }
	return true
}

// put stores a value at a dot path, a copy through JSON.
pub fn put[T](mut s Session, key string, v T) {
	s.put_any(key, to_any(v))
}

// put_any stores a JSON value at a dot path.
pub fn (mut s Session) put_any(key string, v json2.Any) {
	copied := copy(v)
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	dot_set(mut s.payload.data, key, copied)
}

// to_any returns a value as JSON.
pub fn to_any[T](v T) json2.Any {
	$if T is json2.Any {
		return v
	} $else {
		return json2.decode[json2.Any](json2.encode(v)) or { json2.Any(json2.null) }
	}
}

fn copy(v json2.Any) json2.Any {
	return json2.decode[json2.Any](v.json_str()) or { json2.Any(json2.null) }
}

// pull returns the value at key as T and removes it.
pub fn pull[T](mut s Session, key string) ?T {
	s.mu.lock()
	v := dot_get(json2.Any(s.payload.data), key)
	dot_forget(mut s.payload.data, key)
	s.mu.unlock()
	found := v?
	return decode_value[T](found)
}

// forget removes keys.
pub fn (mut s Session) forget(keys ...string) {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	for key in keys {
		dot_forget(mut s.payload.data, key)
	}
}

// flush removes all data but keeps the token, so open forms still submit.
pub fn (mut s Session) flush() {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.payload = Payload{
		token: s.payload.token
	}
}

// all returns a copy of all the session's data.
pub fn (mut s Session) all() map[string]json2.Any {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return copy(json2.Any(s.payload.data)).as_map()
}

// flash stores a value for this request and the next.
pub fn flash[T](mut s Session, key string, v T) {
	s.flash_any(key, to_any(v))
}

// flash_any stores a JSON value for this request and the next.
pub fn (mut s Session) flash_any(key string, v json2.Any) {
	copied := copy(v)
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	dot_set(mut s.payload.data, key, copied)
	s.payload.flash_new = append_unique(s.payload.flash_new, key)
	s.payload.flash_old = without(s.payload.flash_old, key)
}

// now stores a value for this request only.
pub fn now[T](mut s Session, key string, v T) {
	copied := copy(to_any(v))
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	dot_set(mut s.payload.data, key, copied)
	s.payload.flash_old = append_unique(s.payload.flash_old, key)
}

// reflash keeps all flash data for one more request.
pub fn (mut s Session) reflash() {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.payload.flash_new = append_unique(s.payload.flash_new, ...s.payload.flash_old)
	s.payload.flash_old = []string{}
}

// keep keeps some flash data for one more request.
pub fn (mut s Session) keep(keys ...string) {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.payload.flash_new = append_unique(s.payload.flash_new, ...keys)
	s.payload.flash_old = without(s.payload.flash_old, ...keys)
}

// age_flash ends a request's flash data: the old goes, and the new becomes
// old.
pub fn (mut s Session) age_flash() {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	for key in s.payload.flash_old {
		dot_forget(mut s.payload.data, key)
	}
	s.payload.flash_old = s.payload.flash_new.clone()
	s.payload.flash_new = []string{}
}

const password_fields = ['password', 'password_confirmation', 'current_password']

// flash_input flashes a request's input for the next request's forms,
// without password fields at any depth or the root _form field.
pub fn (mut s Session) flash_input(input map[string]json2.Any) {
	copied := copy(json2.Any(input))
	kept := scrub_input_map(copied.as_map(), true)
	s.flash_any(old_input_key, json2.Any(kept))
}

fn scrub_input_map(input map[string]json2.Any, root bool) map[string]json2.Any {
	mut kept := map[string]json2.Any{}
	for key, v in input {
		if key in password_fields || (root && key == '_form') {
			continue
		}
		kept[key] = scrub_input_value(v)
	}
	return kept
}

fn scrub_input_value(v json2.Any) json2.Any {
	if v is map[string]json2.Any {
		return json2.Any(scrub_input_map(v, false))
	}
	if v is []json2.Any {
		return json2.Any(v.map(scrub_input_value(it)))
	}
	return v
}

// old_input returns the input the previous request flashed at key.
pub fn (mut s Session) old_input(key string) ?json2.Any {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	v := dot_get(json2.Any(s.payload.data), old_input_key + '.' + key)?
	return copy(v)
}

// flash_errors flashes a form's validation errors under a bag, default
// when bag is ''.
pub fn (mut s Session) flash_errors(bag string, fields validation.Errors) {
	mut bags := s.error_bags()
	bags[if bag == '' { default_bag } else { bag }] = fields
	mut stored := map[string]json2.Any{}
	for name, errs in bags {
		stored[name] = json2.Any(errs.map(json2.Any({
			'field':    json2.Any(it.field)
			'messages': json2.Any(it.messages.map(json2.Any(it)))
		})))
	}
	s.flash_any(errors_key, json2.Any(stored))
}

// errors returns a bag's flashed validation errors.
pub fn (mut s Session) errors(bag string) validation.Errors {
	return s.error_bags()[if bag == '' { default_bag } else { bag }] or { validation.Errors([]) }
}

// error_bags returns every bag of flashed validation errors.
pub fn (mut s Session) error_bags() map[string]validation.Errors {
	stored := s.get(errors_key) or { return map[string]validation.Errors{} }
	mut bags := map[string]validation.Errors{}
	if stored is map[string]json2.Any {
		for name, list in stored {
			mut errs := []validation.FieldError{}
			if list is []json2.Any {
				for item in list {
					m := item.as_map()
					errs << validation.FieldError{
						field:    (m['field'] or { json2.Any('') }).str()
						messages: strings_of(m['messages'] or { json2.Any(json2.null) })
					}
				}
			}
			bags[name] = validation.Errors(errs)
		}
	}
	return bags
}

// token returns the session's CSRF token.
pub fn (mut s Session) token() string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.payload.token
}

// regenerate_token gives the session a new CSRF token.
pub fn (mut s Session) regenerate_token() {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.payload.token = random(id_length)
}

// regenerate gives the session a new ID and token, keeping its data, and
// destroys the old ID's session when it is saved, as logging in should.
pub fn (mut s Session) regenerate() {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.payload.token = random(id_length)
	s.destroyed << s.id
	s.id = new_id()
}

// invalidate removes the data and regenerates the session, as logging out
// should.
pub fn (mut s Session) invalidate() {
	s.flush()
	s.regenerate()
}

// destroyed returns the IDs whose sessions saving destroys.
pub fn (mut s Session) destroyed() []string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.destroyed.clone()
}

// destroy_other_sessions ends the user's other sessions when this one is
// saved, with stores that know a session's user.
pub fn (mut s Session) destroy_other_sessions(user_id string) {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.others_of = user_id
}

// others_destroyed returns the user whose other sessions saving ends.
pub fn (mut s Session) others_destroyed() string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.others_of
}

// previous_url returns the URL of the visitor's previous page.
pub fn (mut s Session) previous_url() string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.payload.previous_url
}

// set_previous_url records the URL of the page the visitor is on.
pub fn (mut s Session) set_previous_url(url string) {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.payload.previous_url = url
}

fn append_unique(keys []string, more ...string) []string {
	mut out := keys.clone()
	for key in more {
		if key !in out {
			out << key
		}
	}
	return out
}

fn without(keys []string, remove ...string) []string {
	return keys.filter(it !in remove)
}
