// The Go port's cookie/cookie_test.go, and Go's cookie writing and reading.
module cookie

import encoding.base64
import time
import x.json2
import laravel.crypt

const test_key = 'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
const test_other_key = 'base64:AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI='

fn encrypter(k string, previous ...string) &crypt.Encrypter {
	return crypt.new(k, .aes_256_cbc, ...previous) or { panic(err) }
}

fn test_constructors() {
	assert session('theme', 'dark') == Cookie{
		name:      'theme'
		value:     'dark'
		http_only: true
	}
	assert new('theme', 'dark', 0) == session('theme', 'dark')
	assert new('theme', 'dark', 90 * time.minute).max_age == 5400
	assert new('theme', 'dark', time.millisecond).max_age == 1
	assert forever('consent', 'yes').max_age == 400 * 24 * 60 * 60
	assert forget('tour') == Cookie{
		name:      'tour'
		max_age:   -1
		http_only: true
	}
}

fn test_encrypted_values_decrypt_only_for_their_cookie() {
	e := encrypter(test_key)
	value := encrypt(e, 'theme', 'dark')
	assert decrypt(e, 'theme', value) or { '' } == 'dark'
	assert decrypt(e, 'other', value) == none
	assert decrypt(e, 'theme', 'dark') == none
}

// hash_hmac('sha1', 'themev2', str_repeat("\x01", 32)) in PHP.
fn test_encrypted_values_have_laravels_prefix() {
	e := encrypter(test_key)
	plain := e.decrypt_string(encrypt(e, 'theme', 'dark'))!
	assert plain == 'ffff220319ef5cbe2f9e6dbc84a7a78afb7a7497|dark'
}

fn test_values_from_a_previous_key_decrypt() {
	old := encrypter(test_other_key)
	rotated := encrypter(test_key, test_other_key)
	assert decrypt(rotated, 'theme', encrypt(old, 'theme', 'dark')) or { '' } == 'dark'
}

fn test_escape_matches_rawurlencode() {
	tests := {
		'dark':                 'dark'
		'a b':                  'a%20b'
		'a+b':                  'a%2Bb'
		'a=b;c':                'a%3Db%3Bc'
		'café':                 'caf%C3%A9'
		'A-Z_a.z~0':            'A-Z_a.z~0'
		'{"id":"x"}':           '%7B%22id%22%3A%22x%22%7D'
		'100%':                 '100%25'
		'eyJpdiI6==':           'eyJpdiI6%3D%3D'
		'line\nbreak':          'line%0Abreak'
	}
	for value, want in tests {
		assert escape(value) == want
		assert unescape(want) == value
	}
	assert unescape('100%') == '100%'
	assert unescape('a+b') == 'a+b'
	assert unescape('%4') == '%4'
	assert unescape('%zz') == '%zz'
}

fn test_encrypted_values_are_laravel_payloads() {
	raw := base64.decode_str(encrypt(encrypter(test_key), 'theme', 'dark'))
	payload := (json2.decode[json2.Any](raw)!).as_map()
	for field in ['iv', 'value', 'mac'] {
		assert (payload[field] or { json2.Any('') }).str() != ''
	}
}

// Go's Cookie.String.
fn test_cookies_are_written_as_gos() {
	assert Cookie{
		name:  'cookie-1'
		value: 'v\$1'
	}.str() == 'cookie-1=v\$1'
	assert Cookie{
		name:    'cookie-2'
		value:   'two'
		max_age: 3600
	}.str() == 'cookie-2=two; Max-Age=3600'
	assert Cookie{
		name:   'cookie-3'
		value:  'three'
		domain: '.example.com'
	}.str() == 'cookie-3=three; Domain=example.com'
	assert Cookie{
		name:  'cookie-4'
		value: 'four'
		path:  '/restricted/'
	}.str() == 'cookie-4=four; Path=/restricted/'
	assert Cookie{
		name:   'cookie-5'
		value:  'five'
		domain: 'wrong;bad.abc'
	}.str() == 'cookie-5=five'
	assert Cookie{
		name:   'cookie-6'
		value:  'six'
		domain: 'bad-.abc'
	}.str() == 'cookie-6=six'
	assert Cookie{
		name:   'cookie-7'
		value:  'seven'
		domain: '127.0.0.1'
	}.str() == 'cookie-7=seven; Domain=127.0.0.1'
	assert Cookie{
		name:   'cookie-8'
		value:  'eight'
		domain: '::1'
	}.str() == 'cookie-8=eight'
	assert Cookie{
		name:    'cookie-9'
		value:   'expiring'
		expires: time.unix(1257894000)
	}.str() == 'cookie-9=expiring; Expires=Tue, 10 Nov 2009 23:00:00 GMT'
	assert Cookie{
		name:    'cookie-10'
		value:   'expiring-1601'
		expires: time.new(year: 1601, month: 1, day: 1)
	}.str() == 'cookie-10=expiring-1601; Expires=Mon, 01 Jan 1601 01:00:00 GMT'.replace('01:00:00', '00:00:00')
	assert Cookie{
		name:    'cookie-11'
		value:   'invalid-expiry'
		expires: time.new(year: 1600, month: 1, day: 1)
	}.str() == 'cookie-11=invalid-expiry'
	assert Cookie{
		name:      'cookie-12'
		value:     'samesite-default'
		same_site: .default_mode
	}.str() == 'cookie-12=samesite-default'
	assert Cookie{
		name:      'cookie-13'
		value:     'samesite-lax'
		same_site: .lax
	}.str() == 'cookie-13=samesite-lax; SameSite=Lax'
	assert Cookie{
		name:      'cookie-14'
		value:     'samesite-strict'
		same_site: .strict
	}.str() == 'cookie-14=samesite-strict; SameSite=Strict'
	assert Cookie{
		name:      'cookie-15'
		value:     'samesite-none'
		same_site: .none_mode
	}.str() == 'cookie-15=samesite-none; SameSite=None'
	assert Cookie{
		name:        'cookie-16'
		value:       'partitioned'
		same_site:   .none_mode
		secure:      true
		path:        '/'
		partitioned: true
	}.str() == 'cookie-16=partitioned; Path=/; Secure; SameSite=None; Partitioned'
	assert Cookie{
		name:  'special-1'
		value: 'a z'
	}.str() == 'special-1="a z"'
	assert Cookie{
		name:  'special-2'
		value: ' z'
	}.str() == 'special-2=" z"'
	assert Cookie{
		name:  'special-4'
		value: ','
	}.str() == 'special-4=","'
	assert Cookie{
		name:  'empty-value'
		value: ''
	}.str() == 'empty-value='
	assert Cookie{
		name: ''
	}.str() == ''
	assert Cookie{
		name: '\t'
	}.str() == ''
	assert Cookie{
		name:  'a'
		value: 'b\x00c"d;e\\f'
	}.str() == 'a=bcdef'
	assert Cookie{
		name:   'cookie-17'
		value:  'v'
		path:   '/a;b'
	}.str() == 'cookie-17=v; Path=/ab'
}

// Go's readCookies.
fn test_cookie_headers_are_read_as_gos() {
	assert read_cookies(['Cookie-1=v\$1', 'c2=v2']).map('${it.name}=${it.value}') == [
		'Cookie-1=v\$1', 'c2=v2']
	assert read_cookies(['Cookie-1=v\$1; c2=v2']).map('${it.name}=${it.value}') == ['Cookie-1=v\$1',
		'c2=v2']
	assert read_cookies(['Cookie-1="v\$1"; c2="v2"']).map('${it.name}=${it.value}:${it.quoted}') == [
		'Cookie-1=v\$1:true', 'c2=v2:true']
	assert read_cookies(['Cookie-1=v\$1; c2=v2;']).len == 2
	assert read_cookies(['  a=1 ;  ; b = 2 ']).map('${it.name}=${it.value}') == ['a=1', 'b= 2']
	assert read_cookies(['bad name=1; ok=2; v=a;b']).map(it.name) == ['ok', 'v', 'b']
	assert read_cookies(['x=a"b; y="; z']).map('${it.name}=${it.value}') == ['z=']
}

fn test_set_cookie_headers_are_read_back() {
	c := parse_set_cookie('theme=dark%3B; Path=/; Max-Age=3600; HttpOnly; Secure; SameSite=Lax') or {
		panic('none')
	}
	assert c.name == 'theme' && c.value == 'dark%3B' && c.path == '/' && c.max_age == 3600
	assert c.http_only && c.secure && c.same_site == .lax
	assert (parse_set_cookie('gone=; Max-Age=0') or { panic('none') }).max_age == -1
	e := parse_set_cookie('x=1; Expires=Tue, 10 Nov 2009 23:00:00 GMT') or { panic('none') }
	assert e.expires.unix() == 1257894000
	assert parse_set_cookie('novalue') == none
}
