// Module crypt encrypts and decrypts values with the application's key,
// in Laravel's payload format, so the application and Laravel Classic
// read each other's encrypted values and cookies. Ported from the Go
// port's crypt package.
module crypt

import context
import crypto.aes
import crypto.cipher
import crypto.hmac
import crypto.rand
import crypto.sha256
import encoding.base64
import encoding.hex
import x.json2

// Cipher is the algorithm that encrypts values.
pub enum Cipher {
	aes_256_cbc
	aes_128_cbc
	aes_256_gcm
	aes_128_gcm
}

const cipher_names = {
	Cipher.aes_256_cbc: 'aes-256-cbc'
	.aes_128_cbc:       'aes-128-cbc'
	.aes_256_gcm:       'aes-256-gcm'
	.aes_128_gcm:       'aes-128-gcm'
}

// parse_cipher reads a cipher's name, such as aes-256-cbc, in any case.
pub fn parse_cipher(name string) !Cipher {
	for c, n in cipher_names {
		if n == name.to_lower() {
			return c
		}
	}
	return error('crypt: the cipher "${name}" isn\'t supported; supported ciphers are aes-128-cbc, aes-256-cbc, aes-128-gcm, and aes-256-gcm')
}

// str returns the cipher's name as Laravel writes it: AES-256-CBC.
pub fn (c Cipher) str() string {
	return (cipher_names[c] or { '' }).to_upper()
}

// key_size returns the size of the cipher's key in bytes.
pub fn (c Cipher) key_size() int {
	return if c in [.aes_128_cbc, .aes_128_gcm] { 16 } else { 32 }
}

fn (c Cipher) aead() bool {
	return c in [.aes_256_gcm, .aes_128_gcm]
}

fn (c Cipher) iv_size() int {
	return if c.aead() { 12 } else { 16 }
}

const gcm_tag_size = 16
const block_size = 16

// The ways a payload fails to decrypt.
pub const error_invalid_payload = 'crypt: the payload is invalid'
pub const error_invalid_mac = 'crypt: the MAC is invalid'
pub const error_decrypt = 'crypt: could not decrypt the data'
pub const error_missing_key = 'crypt: no application encryption key has been specified; run `v run . key:generate` to create one'

// Encrypter encrypts with the application's key, and decrypts with it or
// one of the keys it replaced.
@[heap]
pub struct Encrypter {
	// keys are the current key, then the previous ones.
	keys   [][]u8
	cipher Cipher
}

// new returns an Encrypter for a key, as APP_KEY holds it: raw bytes, or
// base64 with a base64: prefix. previous are the keys it replaced, from
// APP_PREVIOUS_KEYS, which still decrypt.
pub fn new(key string, c Cipher, previous ...string) !&Encrypter {
	if key == '' {
		return error(error_missing_key)
	}
	mut keys := [parse_key(key, c)!]
	for i, p in previous {
		keys << parse_key(p, c) or {
			return error("crypt: key ${i + 1} of APP_PREVIOUS_KEYS isn't a valid ${c} key; list previous keys as they were set in APP_KEY, with their base64: prefix")
		}
	}
	return &Encrypter{
		keys:   keys
		cipher: c
	}
}

fn parse_key(key string, c Cipher) ![]u8 {
	mut raw := key.bytes()
	if key.starts_with('base64:') {
		raw = decode_base64(key[7..]) or {
			return error("crypt: the application encryption key isn't valid base64")
		}
	}
	if raw.len != c.key_size() {
		return error('crypt: the application encryption key is ${raw.len} bytes, but ${c} needs ${c.key_size()}; run `v run . key:generate --force` to replace it')
	}
	return raw
}

// generate_key returns a random key for the cipher, as APP_KEY holds it.
pub fn generate_key(c Cipher) string {
	key := rand.bytes(c.key_size()) or { panic(err) }
	return 'base64:' + base64.encode(key)
}

// cipher returns the cipher the encrypter uses.
pub fn (e &Encrypter) cipher() Cipher {
	return e.cipher
}

// keys returns the current key, then the previous keys.
pub fn (e &Encrypter) keys() [][]u8 {
	return e.keys
}

// encrypt_string encrypts text as it is.
pub fn (e &Encrypter) encrypt_string(value string) string {
	return e.encrypt_bytes(value.bytes())
}

// decrypt_string decrypts a payload that encrypt_string made, or Laravel
// Classic's encryptString.
pub fn (e &Encrypter) decrypt_string(payload string) !string {
	plaintext, _ := e.decrypt_bytes(payload)!
	return plaintext.bytestr()
}

// encrypt encrypts a value as its JSON.
pub fn (e &Encrypter) encrypt[T](value T) string {
	return e.encrypt_bytes(json2.encode(value).bytes())
}

// decrypt decrypts a payload of a value's JSON into a T.
pub fn (e &Encrypter) decrypt[T](payload string) !T {
	plaintext, _ := e.decrypt_bytes(payload)!
	return json2.decode[T](plaintext.bytestr()) or { return error(error_decrypt) }
}

// encrypt_bytes encrypts bytes into Laravel's payload: the base64 of a
// JSON object of the IV, the value, and a MAC for CBC or a tag for GCM.
pub fn (e &Encrypter) encrypt_bytes(plaintext []u8) string {
	iv := rand.bytes(e.cipher.iv_size()) or { panic(err) }
	encoded_iv := base64.encode(iv)
	mut value := ''
	mut mac_text := ''
	mut tag := ''
	if e.cipher.aead() {
		gcm := aes.new_aes_gcm(e.keys[0]) or { panic(err) }
		sealed := gcm.encrypt(plaintext, iv, []u8{}) or { panic(err) }
		at := sealed.len - gcm_tag_size
		value = base64.encode(sealed[..at])
		tag = base64.encode(sealed[at..])
	} else {
		mut padded := pad(plaintext)
		block := aes.new_cipher(e.keys[0]) or { panic(err) }
		mut mode := cipher.new_cbc(block, iv)
		mode.encrypt_blocks(mut padded, padded.clone())
		value = base64.encode(padded)
		mac_text = hex.encode(mac(e.keys[0], encoded_iv, value))
	}
	json := '{"iv":"${encoded_iv}","value":"${value}","mac":"${mac_text}","tag":"${tag}"}'
	return base64.encode(json.bytes())
}

// decrypt_bytes decrypts a payload, and reports whether a previous key
// decrypted it.
pub fn (e &Encrypter) decrypt_bytes(encoded string) !([]u8, bool) {
	raw := decode_base64(encoded.trim_space()) or { return error(error_invalid_payload) }
	fields := payload_of(raw.bytestr()) or { return error(error_invalid_payload) }
	iv := decode_base64(fields.iv) or { return error(error_invalid_payload) }
	ciphertext := decode_base64(fields.value) or { return error(error_invalid_payload) }
	tag := decode_base64(fields.tag) or { return error(error_invalid_payload) }
	if iv.len != e.cipher.iv_size() {
		return error(error_invalid_payload)
	}
	if e.cipher.aead() {
		return e.decrypt_gcm(iv, ciphertext, tag)
	}
	return e.decrypt_cbc(fields, iv, ciphertext, tag)
}

fn (e &Encrypter) decrypt_cbc(fields Payload, iv []u8, ciphertext []u8, tag []u8) !([]u8, bool) {
	if tag.len != 0 {
		return error(error_decrypt)
	}
	want := hex.decode(fields.mac) or { return error(error_invalid_mac) }
	if fields.mac.len % 2 != 0 || !fields.mac.bytes().all(it.is_hex_digit()) {
		return error(error_invalid_mac)
	}
	for i, secret in e.keys {
		if !hmac.equal(mac(secret, fields.iv, fields.value), want) {
			continue
		}
		if ciphertext.len == 0 || ciphertext.len % block_size != 0 {
			return error(error_decrypt)
		}
		mut opened := []u8{len: ciphertext.len}
		block := aes.new_cipher(secret) or { return error(error_decrypt) }
		mut mode := cipher.new_cbc(block, iv)
		mode.decrypt_blocks(mut opened, ciphertext)
		return unpad(opened)!, i > 0
	}
	return error(error_invalid_mac)
}

fn (e &Encrypter) decrypt_gcm(iv []u8, ciphertext []u8, tag []u8) !([]u8, bool) {
	if tag.len != gcm_tag_size {
		return error(error_decrypt)
	}
	mut sealed := ciphertext.clone()
	sealed << tag
	for i, secret in e.keys {
		gcm := aes.new_aes_gcm(secret) or { continue }
		if opened := gcm.decrypt(sealed, iv, []u8{}) {
			return opened, i > 0
		}
	}
	return error(error_decrypt)
}

// Payload is the JSON inside a payload.
struct Payload {
	iv    string
	value string
	mac   string
	tag   string
}

// payload_of reads the JSON object inside a payload. A field that is left
// out is empty; one that isn't text makes the payload invalid.
fn payload_of(text string) !Payload {
	parsed := json2.decode[json2.Any](text)!
	if parsed !is map[string]json2.Any {
		return error('not an object')
	}
	object := parsed as map[string]json2.Any
	mut fields := map[string]string{}
	for name in ['iv', 'value', 'mac', 'tag'] {
		if field := object[name] {
			if field is string {
				fields[name] = field
			} else if field !is json2.Null {
				return error('${name} isn\'t text')
			}
		}
	}
	return Payload{
		iv:    fields['iv'] or { '' }
		value: fields['value'] or { '' }
		mac:   fields['mac'] or { '' }
		tag:   fields['tag'] or { '' }
	}
}

fn mac(key []u8, iv string, value string) []u8 {
	mut data := iv.bytes()
	data << value.bytes()
	return hmac.new(key, data, sha256.sum, sha256.block_size)
}

fn pad(plaintext []u8) []u8 {
	n := block_size - plaintext.len % block_size
	mut padded := plaintext.clone()
	for _ in 0 .. n {
		padded << u8(n)
	}
	return padded
}

fn unpad(plaintext []u8) ![]u8 {
	n := int(plaintext[plaintext.len - 1])
	if n == 0 || n > block_size || n > plaintext.len {
		return error(error_decrypt)
	}
	for b in plaintext[plaintext.len - n..] {
		if int(b) != n {
			return error(error_decrypt)
		}
	}
	return plaintext[..plaintext.len - n].clone()
}

// decode_base64 reads standard base64 strictly, as Go's StdEncoding does:
// padded, without characters outside the alphabet, but for line breaks.
fn decode_base64(text string) ![]u8 {
	clean := text.replace('\r', '').replace('\n', '')
	if clean.len % 4 != 0 {
		return error('base64 is a whole number of four characters')
	}
	for i, c in clean {
		if c.is_letter() || c.is_digit() || c == `+` || c == `/` {
			continue
		}
		if c == `=` && i >= clean.len - 2 && clean[i..].bytes().all(it == `=`) {
			continue
		}
		return error('not base64')
	}
	decoded := base64.decode(clean)
	if base64.encode(decoded) != clean {
		return error('not canonical base64')
	}
	return decoded
}

// Source gives the application's encrypter: the application does, in the
// context of each request, job and command.
pub interface Source {
	encrypter() !&Encrypter
}

const source_key = 'laravel.crypt'

// Boxed holds a Source in a context.
@[heap]
struct Boxed {
	source Source
}

// with_source returns a context whose application encrypts with source.
pub fn with_source(ctx context.Context, source Source) context.Context {
	return context.with_value(ctx, source_key, context.Any(&Boxed{
		source: source
	}))
}

// from returns the application's encrypter.
pub fn from(ctx context.Context) !&Encrypter {
	return encrypter(ctx, 'crypt.from')
}

fn encrypter(ctx context.Context, function string) !&Encrypter {
	v := ctx.value(source_key) or {
		return error("${function} needs the application's context: pass the request, or the context a job or command receives")
	}
	if v is &Boxed {
		return v.source.encrypter()
	}
	return error("${function} needs the application's context: pass the request, or the context a job or command receives")
}

// encrypt_string encrypts text with the application's key.
pub fn encrypt_string(ctx context.Context, value string) !string {
	return encrypter(ctx, 'crypt.encrypt_string')!.encrypt_string(value)
}

// decrypt_string decrypts a payload with the application's keys.
pub fn decrypt_string(ctx context.Context, payload string) !string {
	return encrypter(ctx, 'crypt.decrypt_string')!.decrypt_string(payload)
}

// encrypt encrypts a value's JSON with the application's key.
pub fn encrypt[T](ctx context.Context, value T) !string {
	return encrypter(ctx, 'crypt.encrypt')!.encrypt(value)
}

// decrypt decrypts a payload of a value's JSON with the application's keys.
pub fn decrypt[T](ctx context.Context, payload string) !T {
	return encrypter(ctx, 'crypt.decrypt')!.decrypt[T](payload)
}
