module crypt

import crypto.hmac
import crypto.sha1
import encoding.base64
import encoding.hex
import laravel.regexp
import x.json2

// Ported from the Go port's crypt/crypt_test.go and encrypted_test.go.
// The payloads are Laravel Classic's, made with the key of 32 bytes of 7,
// or its first 16 bytes for AES-128.

const laravel_plaintext = 'Hello from Laravel, with ünïcödé & </script>'
const laravel_aes_256_cbc = 'eyJpdiI6Inl5QmRvUE4wQnN0VW9vOUR1TUloRGc9PSIsInZhbHVlIjoiQzZxQktOa1hrVE5TWEl4YUVCdWlPM2d1cW0xbCszeWpTbHJEMjFNVldXK1lxZXhCSXJMaFNIOTYvdVI3bWY5cERlclBna0p0NXpMS2Z5UjN4d25wTGc9PSIsIm1hYyI6ImU2NGI2ODEzMGU5YWU1MjFhZGEwNDdlZmEyOGQwYmEwOWYyMzgyNzllYmY4NjMyYjNiN2Q1ODFiNGNhYmRjYTgiLCJ0YWciOiIifQ=='
const laravel_aes_128_cbc = 'eyJpdiI6InErUHA2aGU2NmpuUHJRdUJWUkFWVEE9PSIsInZhbHVlIjoiREwxWmhFdlcyTHpjWWl0V2wrN3RHNXpLcDh5VU9SQXJXeE9qejk0QjZPZDRJV1BnYU95bzZLcFd3Nm9nNTZ0WjBsS0FGTTBma05Jdi9UcHhQRUNmc2c9PSIsIm1hYyI6IjVhNGJiMWZiNzZjMDUzZDA5YTJiZjJhYzkxZjQ5NGQ2NzE4ZjU1M2FjOGMwYTMzNmJlNDI3NDQzMTE4YTdmMDAiLCJ0YWciOiIifQ=='
const laravel_aes_256_gcm = 'eyJpdiI6Ii9RY3hCVEtpM0htVFZWVGoiLCJ2YWx1ZSI6ImJUZ0t0a1NtR2ZwbmxJS0RhTExGRUp3SHBtSW5wZXY2Z2tmdmE5OFZCalhUNTNMUURTTFhheVBFL2pnLzE2a1YiLCJtYWMiOiIiLCJ0YWciOiJ2MThIdWVVSXBsaE1oZldyaWFhUFdnPT0ifQ=='
const laravel_aes_128_gcm = 'eyJpdiI6ImpiaVJmaVVvMWhoNzQyN3EiLCJ2YWx1ZSI6IkxGTlhGSDdvc2RLQWFjenRSTktCSm9ZRXhGRENTaTNJZXI1K3J5ay9wNVdjVFRubmlUMEVYTHhOTlJ1ckJWY00iLCJtYWMiOiIiLCJ0YWciOiJrS3luYk11UmVRY3V6NGw1VHZXakhBPT0ifQ=='
// The theme cookie with the value dark, as EncryptCookies sets it.
const laravel_cookie = 'eyJpdiI6InFmNWt0T1ArMnBpRDdmQjZ4eVdzWFE9PSIsInZhbHVlIjoiQzJ1VkMwSmNQSFlvYldrdU1hd1RuVW9ZMTI2S1FGN2JEUlhKaXZxaXBMaEJkOUpnYWg5ZTUxd3VTcDFoS0lrYiIsIm1hYyI6IjQ1OWUzNmM2ZDBkMDFhYWU3YzM5ODAzMjZhYjc2MWY4OGFlODMyMWQyNTU5YTE5Y2Q2MmExZWEwZTQ4ZTQ4NzYiLCJ0YWciOiIifQ=='
// "rotated", encrypted with the key of 32 bytes of 9.
const laravel_previous_key = 'eyJpdiI6IjRnd0dxVjl6djRSN1ZOQzEvRGhOK3c9PSIsInZhbHVlIjoiUE1TS1VDRGZvTXMybjFnd2JkSU00QT09IiwibWFjIjoiMjY0YjcxNzc2YjkwMDJkNjYxNmI1MWU5ZDc1MDE1Yjg1ZWNjMzZiNDM2MmI0NWZkMGM0ODNlMTAwNDFmZWVlYiIsInRhZyI6IiJ9'

const ciphers = [Cipher.aes_128_cbc, .aes_256_cbc, .aes_128_gcm, .aes_256_gcm]

// key returns the fixtures' key for the cipher: bytes of b.
fn fixture_key(c Cipher, b u8) string {
	return []u8{len: c.key_size(), init: b}.bytestr()
}

fn fixture_encrypter(c Cipher) &Encrypter {
	return new(fixture_key(c, 7), c) or { panic(err) }
}

// tamper rewrites the JSON inside a payload.
fn tamper(payload string, change fn (json string) string) string {
	raw := base64.decode(payload).bytestr()
	return base64.encode(change(raw).bytes())
}

// flip changes the first character of a JSON field's value, keeping it
// valid base64 or hex.
fn flip(field string) fn (string) string {
	return fn [field] (json string) string {
		at := json.index('"${field}":"') or { panic('no ${field}') } + field.len + 4
		replacement := if json[at] == `0` { '1' } else { '0' }
		return json[..at] + replacement + json[at + 1..]
	}
}

fn test_decrypts_laravel_payloads() {
	for c, payload in {
		Cipher.aes_256_cbc: laravel_aes_256_cbc
		.aes_128_cbc:       laravel_aes_128_cbc
		.aes_256_gcm:       laravel_aes_256_gcm
		.aes_128_gcm:       laravel_aes_128_gcm
	} {
		got := fixture_encrypter(c).decrypt_string(payload)!
		assert got == laravel_plaintext, c.str()
	}
}

fn test_decrypts_laravel_cookies() {
	e := fixture_encrypter(.aes_256_cbc)
	got := e.decrypt_string(laravel_cookie)!
	prefix := hmac.new(e.keys()[0], 'themev2'.bytes(), sha1.sum, sha1.block_size)
	assert got == hex.encode(prefix) + '|dark'
}

struct Order {
	id    int
	items []string
}

fn test_round_trips() {
	for c in ciphers {
		e := fixture_encrypter(c)
		payload := e.encrypt_string(laravel_plaintext)
		assert e.decrypt_string(payload)! == laravel_plaintext, c.str()
		sealed := e.encrypt(Order{
			id:    7
			items: ['desk', 'lamp']
		})
		got := e.decrypt[Order](sealed)!
		assert got.id == 7 && got.items == ['desk', 'lamp'], c.str()
	}
}

fn test_payloads_use_laravels_format() {
	for c, format in {
		Cipher.aes_256_cbc: '^\\{"iv":"[A-Za-z0-9+/]{22}==","value":"[A-Za-z0-9+/=]+","mac":"[0-9a-f]{64}","tag":""\\}$'
		.aes_256_gcm:       '^\\{"iv":"[A-Za-z0-9+/]{16}","value":"[A-Za-z0-9+/=]+","mac":"","tag":"[A-Za-z0-9+/]{22}=="\\}$'
	} {
		json := base64.decode(fixture_encrypter(c).encrypt_string(laravel_plaintext)).bytestr()
		re := regexp.must_compile(format)
		assert re.match_string(json), '${c}: ${json}'
	}
}

fn test_each_payload_has_its_own_iv() {
	for c in ciphers {
		e := fixture_encrypter(c)
		assert e.encrypt_string(laravel_plaintext) != e.encrypt_string(laravel_plaintext), c.str()
	}
}

fn failure_of(e &Encrypter, payload string) string {
	e.decrypt_string(payload) or { return err.msg() }
	return ''
}

fn test_rejects_tampered_payloads() {
	for t in [['aes-256-cbc', 'iv', error_invalid_mac], ['aes-256-cbc', 'value', error_invalid_mac],
		['aes-256-cbc', 'mac', error_invalid_mac], ['aes-256-gcm', 'iv', error_decrypt],
		['aes-256-gcm', 'value', error_decrypt], ['aes-256-gcm', 'tag', error_decrypt]] {
		c := parse_cipher(t[0])!
		e := fixture_encrypter(c)
		payload := e.encrypt_string(laravel_plaintext)
		assert failure_of(e, tamper(payload, flip(t[1]))) == t[2], '${t[0]}/${t[1]}'
	}
}

fn test_rejects_a_cbc_payload_with_a_tag() {
	with_tag := tamper(laravel_aes_256_cbc, fn (json string) string {
		return json.replace_once('"tag":""', '"tag":"AAAA"')
	})
	assert failure_of(fixture_encrypter(.aes_256_cbc), with_tag) == error_decrypt
}

fn test_rejects_values_that_arent_payloads() {
	for name, value in {
		'empty':         ''
		'not base64':    'not a payload'
		'not JSON':      base64.encode('not json'.bytes())
		'no fields':     base64.encode('{}'.bytes())
		'short IV':      base64.encode('{"iv":"AAAA","value":"AAAA","mac":"","tag":""}'.bytes())
		'another shape': base64.encode('["iv","value"]'.bytes())
	} {
		assert failure_of(fixture_encrypter(.aes_256_cbc), value) == error_invalid_payload, name
	}
}

fn test_rejects_payloads_encrypted_with_another_key() {
	for c, want in {
		Cipher.aes_256_cbc: error_invalid_mac
		.aes_256_gcm:       error_decrypt
	} {
		other := new(fixture_key(c, 9), c)!
		assert failure_of(fixture_encrypter(c), other.encrypt_string(laravel_plaintext)) == want, c.str()
	}
}

fn test_decrypts_with_previous_keys() {
	current := fixture_key(.aes_256_cbc, 7)
	previous := 'base64:' + base64.encode(fixture_key(.aes_256_cbc, 9).bytes())
	e := new(current, .aes_256_cbc, fixture_key(.aes_256_cbc, 8), previous)!
	assert e.decrypt_string(laravel_previous_key)! == 'rotated'
	assert e.decrypt_string(laravel_aes_256_cbc)! == laravel_plaintext
	// New payloads use the current key only.
	payload := e.encrypt_string('fresh')
	assert fixture_encrypter(.aes_256_cbc).decrypt_string(payload)! == 'fresh'
}

fn test_generated_keys_are_valid_for_their_cipher() {
	for c in ciphers {
		generated := generate_key(c)
		assert generated.starts_with('base64:')
		raw := decode_base64(generated[7..])!
		assert raw.len == c.key_size()
		new(generated, c)!
		assert generated != generate_key(c)
	}
}

fn test_invalid_keys_are_errors() {
	valid := fixture_key(.aes_256_cbc, 7)
	for name, t in {
		'missing':                 ['', '', 'no application encryption key has been specified']
		'wrong size':              [fixture_key(.aes_128_cbc, 7), '', 'is 16 bytes, but AES-256-CBC needs 32']
		'wrong size once decoded': ['base64:' + base64.encode('short'.bytes()), '',
			'is 5 bytes, but AES-256-CBC needs 32']
		'invalid base64':          ['base64:***', '', "isn't valid base64"]
		'invalid previous key':    [valid, 'short', "key 2 of APP_PREVIOUS_KEYS isn't a valid AES-256-CBC key"]
	} {
		previous := if t[1] == '' { []string{} } else { [valid, t[1]] }
		if _ := new(t[0], .aes_256_cbc, ...previous) {
			assert false, '${name}: new succeeded'
		} else {
			assert err.msg().contains(t[2]), '${name}: ${err.msg()}'
		}
	}
	if _ := new('', .aes_256_cbc) {
		assert false
	} else {
		assert err.msg() == error_missing_key
	}
}

fn test_parses_cipher_names() {
	for name, want in {
		'aes-256-cbc': Cipher.aes_256_cbc
		'AES-128-CBC': .aes_128_cbc
		'Aes-256-Gcm': .aes_256_gcm
		'aes-128-gcm': .aes_128_gcm
	} {
		assert parse_cipher(name)! == want, name
	}
	if _ := parse_cipher('des-ede3') {
		assert false
	} else {
		assert err.msg().contains('"des-ede3" isn\'t supported')
	}
	assert Cipher.aes_128_gcm.str() == 'AES-128-GCM'
}

// From encrypted_test.go.

fn test_encrypted_reads_laravel_classics_ciphertext_and_reports_a_previous_key() {
	e := new(fixture_key(.aes_256_cbc, 7), .aes_256_cbc, fixture_key(.aes_256_cbc, 9))!
	for payload, want in {
		laravel_aes_256_cbc:  [laravel_plaintext, 'false']
		laravel_previous_key: ['rotated', 'true']
	} {
		mut token := Encrypted[string]{}
		token.decrypt(e, payload)!
		assert token.value == want[0]
		assert token.uses_previous_key() == (want[1] == 'true')
	}
}

fn test_encrypted_reports_a_previous_key_with_gcm() {
	old := new(fixture_key(.aes_256_gcm, 8), .aes_256_gcm)!
	rotated := new(fixture_key(.aes_256_gcm, 7), .aes_256_gcm, fixture_key(.aes_256_gcm, 8))!
	for e, previous_key in {
		old:     true
		rotated: false
	} {
		payload := Encrypted[string]{
			value: 'ghp_secret'
		}.encrypt(e)
		mut token := Encrypted[string]{}
		token.decrypt(rotated, payload)!
		assert token.value == 'ghp_secret' && token.uses_previous_key() == previous_key
	}
}

type Token = string

struct Hook {
	url    string
	secret string
}

fn test_encrypted_stores_text_for_strings_and_json_for_other_types() {
	e := fixture_encrypter(.aes_256_cbc)
	assert e.decrypt_string(Encrypted[string]{ value: 'ghp_secret' }.encrypt(e))! == 'ghp_secret'
	assert e.decrypt_string(Encrypted[Token]{ value: Token('ghp_secret') }.encrypt(e))! == 'ghp_secret'
	assert e.decrypt_string(Encrypted[[]string]{ value: ['7f3a', '91c2'] }.encrypt(e))! == '["7f3a","91c2"]'
	assert e.decrypt_string(Encrypted[map[string]int]{
		value: {
			'retries': 3
		}
	}.encrypt(e))! == '{"retries":3}'
	assert e.decrypt_string(Encrypted[Hook]{
		value: Hook{
			url:    'https://example.com/deploy'
			secret: 's3'
		}
	}.encrypt(e))! == '{"url":"https://example.com/deploy","secret":"s3"}'
}

fn test_encrypted_decodes_the_json_that_laravel_classic_encrypts() {
	e := fixture_encrypter(.aes_256_cbc)
	payload := e.encrypt_string('{"url":"https:\\/\\/example.com\\/deploy","secret":"s3"}')
	mut hook := Encrypted[Hook]{}
	hook.decrypt(e, payload)!
	assert hook.value == Hook{
		url:    'https://example.com/deploy'
		secret: 's3'
	}
	mut codes := Encrypted[[]string]{}
	if _ := codes.decrypt(e, payload) {
		assert false, 'decrypt into the wrong type succeeded'
	} else {
		assert err.msg().contains('[]string'), err.msg()
	}
}

struct User {
	name  string
	token Encrypted[string]
}

fn test_encrypted_values_stay_out_of_json_and_logs() {
	user := User{
		name:  'Taylor'
		token: Encrypted[string]{
			value: 'ghp_secret'
		}
	}
	printed := '${user}'
	assert !printed.contains('ghp_secret') && printed.contains('Encrypted([redacted])'), printed
	encoded := json2.encode(user)
	assert !encoded.contains('ghp_secret'), encoded
}

fn test_new_encrypted_infers_the_type() {
	enc := new_encrypted('secret-token')
	assert enc.value == 'secret-token'
}
