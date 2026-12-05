// The Go port's session/session_test.go.
module session

import context
import json2
import os
import time

fn test_session_reads_and_writes_dot_paths() {
	mut s := new('', '')
	put(mut s, 'cart.items', ['book'])
	s.put_any('locale', json2.null)
	assert (s.get('cart.items') or { json2.Any(json2.null) }).json_str() == '["book"]'
	assert !s.has('locale') && s.exists('locale'), 'a null value exists but isn\'t held'
	got := pull[[]string](mut s, 'cart.items') or { []string{} }
	assert got == ['book'] && !s.exists('cart.items')
}

fn test_value_converts_stored_json_types() {
	mut s := new('', '')
	put(mut s, 'user_id', 7)
	put(mut s, 'name', 'Taylor')
	assert value[int](mut s, 'user_id') or { 0 } == 7
	assert value[int](mut s, 'name') == none
	assert value[string](mut s, 'missing') == none
}

fn test_values_read_from_the_session_are_copies() {
	mut s := new('', '')
	mut items := ['book']
	put(mut s, 'cart', {
		'items': items
	})
	items[0] = 'changed after put'
	mut cart := s.get('cart') or { json2.Any(json2.null) }.as_map()
	cart['coupon'] = 'SAVE10'
	assert (s.get('cart') or { json2.Any(json2.null) }).json_str() == '{"items":["book"]}'
}

fn test_flash_data_lasts_one_more_request() {
	mut s := new('', '')
	flash(mut s, 'status', 'Saved.')
	now(mut s, 'notice', 'Shown once.')
	s.age_flash()
	assert (s.get('status') or { json2.Any('') }).str() == 'Saved.' && !s.exists('notice')
	s.age_flash()
	assert !s.exists('status'), 'flash data survived a second request'
}

fn test_keep_and_reflash_extend_flash_data() {
	mut s := new('', '')
	flash(mut s, 'status', 'Saved.')
	flash(mut s, 'error', 'Failed.')
	s.age_flash()
	s.keep('status')
	s.age_flash()
	assert (s.get('status') or { json2.Any('') }).str() == 'Saved.' && !s.exists('error')
	s.reflash()
	s.age_flash()
	assert (s.get('status') or { json2.Any('') }).str() == 'Saved.'
}

fn test_regenerate_changes_the_id_and_token_and_keeps_data() {
	mut s := new('', '')
	put(mut s, 'name', 'Taylor')
	old, token := s.id(), s.token()
	s.regenerate()
	assert s.id() != old && valid_id(s.id())
	assert s.token() != token && s.token().len == 40
	assert (s.get('name') or { json2.Any('') }).str() == 'Taylor'
	assert s.destroyed() == [old]
	token2 := s.token()
	s.invalidate()
	assert !s.exists('name') && s.token() != token2 && s.token().len == 40
}

fn test_flush_keeps_the_token() {
	mut s := new('', '')
	put(mut s, 'name', 'Taylor')
	token := s.token()
	s.flush()
	assert !s.exists('name')
	assert s.token() == token
}

fn test_new_replaces_an_id_it_could_not_have_made() {
	mut s := new('../../etc/passwd', '')
	assert valid_id(s.id())
}

fn test_a_session_encodes_and_decodes() {
	mut s := new('', '')
	put(mut s, 'user.name', 'Taylor')
	flash(mut s, 'status', 'Saved.')
	s.set_previous_url('http://localhost/posts')
	mut back := new(s.id(), s.encode())
	assert back.id() == s.id() && back.token() == s.token()
	assert (back.get('user.name') or { json2.Any('') }).str() == 'Taylor'
	assert back.previous_url() == 'http://localhost/posts'
	back.age_flash()
	back.age_flash()
	assert !back.exists('status')
	mut broken := new(s.id(), '{not json')
	assert !broken.exists('user') && broken.token().len == 40
}

fn stores() map[string]Store {
	dir := os.join_path(os.temp_dir(), 'session_test_${os.getpid()}_${new_id()[..6]}')
	return {
		'memory': Store(new_memory_store(time.hour))
		'file':   Store(new_file_store(dir, time.hour))
	}
}

fn test_stores_expire_idle_sessions() {
	for name, st in stores() {
		mut store := st
		ctx := context.background()
		id := new_id()
		assert store.read(ctx, id)! == '', name
		store.write(ctx, id, '{"a":1}', Write{})!
		assert store.read(ctx, id)! == '{"a":1}', name
		store.destroy(ctx, id)!
		assert store.read(ctx, id)! == '', name
	}
	// Past its lifetime, a session has expired.
	mut memory := new_memory_store(time.millisecond)
	id := new_id()
	memory.write(context.background(), id, '{}', Write{})!
	time.sleep(5 * time.millisecond)
	assert memory.read(context.background(), id)! == ''
}

fn test_stores_keep_a_session_destroyed_while_another_request_saves_it() {
	for name, st in stores() {
		mut store := st
		ctx := context.background()
		for _ in 0 .. 200 {
			id := new_id()
			store.write(ctx, id, '{}', Write{})!
			t := spawn fn [mut store, ctx, id] () {
				store.write(ctx, id, '{"saved":true}', Write{ existing: true }) or {}
			}()
			store.destroy(ctx, id)!
			t.wait()
			assert store.read(ctx, id)! == '', '${name}: a save after a destroy brought the session back'
		}
	}
}

fn test_flash_input_scrubs_nested_password_fields() {
	mut s := new('', '')
	input := (json2.decode[json2.Any]('{"password":"top-secret","_form":"signup","user":{"email":"taylor@laravel.com","password":"secret","password_confirmation":"secret","current_password":"old-secret"},"users":[{"name":"Alice","password":"p1"},{"name":"Bob","current_password":"p2"}],"typed":{"password":"typed-secret","role":"editor"}}') or {
		panic(err)
	}).as_map()
	s.flash_input(input)
	for leaked in ['password', '_form', 'user.password', 'user.password_confirmation',
		'user.current_password', 'users.0.password', 'users.1.current_password', 'typed.password'] {
		assert s.old_input(leaked) == none, 'old_input(${leaked}) leaked'
	}
	assert (s.old_input('user.email') or { json2.Any('') }).str() == 'taylor@laravel.com'
	assert (s.old_input('users.0.name') or { json2.Any('') }).str() == 'Alice'
	assert (s.old_input('typed.role') or { json2.Any('') }).str() == 'editor'
	assert (input['user'] or { json2.Any('') }).as_map()['password'] or { json2.Any('') }.str() == 'secret'
}
