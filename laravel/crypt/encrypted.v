module crypt

import x.json2

// Encrypted holds a value that is stored encrypted, such as a model's
// column: text as it is, and any other value as its JSON, as Laravel
// Classic's encrypted casts store them.
//
//	struct Integration {
//		id    i64
//		token crypt.Encrypted[string]
//	}
//
// It prints as Encrypted([redacted]) and writes no JSON, so the value
// stays on the server.
pub struct Encrypted[T] {
pub mut:
	value T
mut:
	previous_key bool
}

// Sealer is a value that encrypts itself to be stored, as Encrypted does:
// a query binds its ciphertext.
pub interface Sealer {
	encrypt(encrypter &Encrypter) string
}

// Opener is a value that decrypts itself from a column, as Encrypted does.
pub interface Opener {
mut:
	decrypt(encrypter &Encrypter, payload string) !
}

// new_encrypted wraps a value to store encrypted.
pub fn new_encrypted[T](v T) Encrypted[T] {
	return Encrypted[T]{
		value: v
	}
}

// encrypt encrypts the value with the encrypter's current key.
pub fn (e Encrypted[T]) encrypt(encrypter &Encrypter) string {
	$if T is string {
		return encrypter.encrypt_string(e.value)
	} $else $if T is $alias {
		$if T.unaliased_typ is string {
			return encrypter.encrypt_string(string(e.value))
		}
	}
	return encrypter.encrypt(e.value)
}

// decrypt decrypts a payload into the value, and notes whether a
// previous key decrypted it.
pub fn (mut e Encrypted[T]) decrypt(encrypter &Encrypter, payload string) ! {
	plaintext, previous_key := encrypter.decrypt_bytes(payload)!
	mut value := e.value
	$if T is string {
		value = plaintext.bytestr()
	} $else $if T is $alias {
		$if T.unaliased_typ is string {
			value = T(plaintext.bytestr())
		} $else {
			value = json2.decode[T](plaintext.bytestr()) or {
				return error("crypt: the value decrypted, but it isn't the JSON of a ${typeof[T]().name}: ${err.msg()}")
			}
		}
	} $else {
		value = json2.decode[T](plaintext.bytestr()) or {
			return error("crypt: the value decrypted, but it isn't the JSON of a ${typeof[T]().name}: ${err.msg()}")
		}
	}
	e.value = value
	e.previous_key = previous_key
}

// uses_previous_key reports whether a key that APP_PREVIOUS_KEYS lists
// decrypted the value, so it should be encrypted again with the current
// key.
pub fn (e Encrypted[T]) uses_previous_key() bool {
	return e.previous_key
}

// str keeps the value out of logs and messages.
pub fn (e Encrypted[T]) str() string {
	return 'Encrypted([redacted])'
}

// to_json keeps the value out of JSON: it writes the redacted marker.
pub fn (e Encrypted[T]) to_json() string {
	return '"Encrypted([redacted])"'
}
