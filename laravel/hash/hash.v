// Module hash hashes and verifies passwords with bcrypt, after the Go
// port's hash package.
//
// Bcrypt is slow on purpose, and its cost factor can go up as hardware
// gets faster. Call make with the request's context, or a job's,
// listener's or command's:
//
//	hashed := hash.make(r, form.password) or { return web.fail(err) }
//
//	if hash.check(form.password, user.password) {
//		// the passwords match
//	}
//
// Put the password rule on password fields, so a password longer than
// max_bytes fails validation on its field rather than in make.
//
// make and Hasher.make write $2y$ hashes; check reads $2y$, $2a$ and $2b$.
module hash

import context
import crypto.bcrypt
import laravel.config
import laravel.validation

// max_bytes is the longest password bcrypt hashes, in bytes. Bcrypt
// ignores the bytes after the first 72, so make refuses a longer password
// with error_too_long rather than hash a part of it.
pub const max_bytes = 72

// min_rounds and max_rounds are the bcrypt cost factors a Hasher takes.
pub const min_rounds = 4
pub const max_rounds = 31

// TooLong is the error of a password longer than max_bytes. A handler
// that fails with it answers 422 Unprocessable Content.
pub struct TooLong {
	Error
}

pub fn (e TooLong) msg() string {
	return 'The password may not be longer than 72 bytes.'
}

pub fn (e TooLong) code() int {
	return 422
}

// password is a rule that a password is at most max_bytes bytes long.
// rule.max counts characters, and a character outside ASCII takes several
// bytes, so a password that passes rule.max(72) can still be too long:
//
//	rule.field(&f.password, rule.required, rule.min(8), hash.password, rule.confirmed)
//
// It reports "The password field must not be greater than 72 bytes.";
// message changes that.
pub const password = PasswordRule{}

// PasswordRule is the rule of password.
pub struct PasswordRule {
	text string
}

// message returns a copy that reports text when the check fails.
pub fn (r PasswordRule) message(text string) PasswordRule {
	return PasswordRule{
		text: text
	}
}

// validate checks that the field is at most max_bytes bytes long.
pub fn (r PasswordRule) validate(_ context.Context, f validation.Field) ! {
	if f.str().len <= max_bytes {
		return
	}
	return validation.Failure{
		rule:    'max_bytes'
		message: if r.text != '' {
			r.text
		} else {
			'The :attribute field must not be greater than :max bytes.'
		}
		replace: {
			'max': max_bytes.str()
		}
	}
}

// make returns the bcrypt hash of a password with the BCRYPT_ROUNDS cost
// factor of the application that ctx carries.
pub fn make(ctx context.Context, plain string) !string {
	return from(ctx).make(plain)
}

// needs_rehash reports whether a hash has another cost factor than the
// application's, or isn't a $2y$ hash. Call it right after check succeeds,
// while you still have the password.
pub fn needs_rehash(ctx context.Context, hashed string) bool {
	return from(ctx).needs_rehash(hashed)
}

// from returns the Hasher of the application that ctx carries, with its
// BCRYPT_ROUNDS.
pub fn from(ctx context.Context) Hasher {
	return Hasher{
		rounds: config.from(ctx).hashing.rounds
	}
}

// Hasher hashes and checks passwords with bcrypt. Its zero value uses the
// default cost factor of 12 rounds.
pub struct Hasher {
pub:
	// rounds is the bcrypt cost factor, usually from BCRYPT_ROUNDS. Each
	// one more doubles the time a hash takes. Zero is the default, 12.
	rounds int
}

fn (h Hasher) cost() int {
	return if h.rounds == 0 { 12 } else { h.rounds }
}

// make returns the bcrypt hash of a password, as $2y$. It fails with
// TooLong for a password longer than max_bytes, and when the rounds are
// outside min_rounds and max_rounds.
pub fn (h Hasher) make(plain string) !string {
	if plain.len > max_bytes {
		return TooLong{}
	}
	rounds := h.cost()
	if rounds < min_rounds || rounds > max_rounds {
		return error('hash: bcrypt takes a cost from ${min_rounds} to ${max_rounds}, not ${rounds}')
	}
	hashed := bcrypt.generate_from_password(plain.bytes(), rounds) or {
		return error('hash: ${err.msg()}')
	}
	// A $2a$ hash is the same as a $2y$ one, which other bcrypt libraries
	// write and expect.
	return '$2y$' + hashed.all_after('$2a$')
}

// needs_rehash reports whether a hash has another cost factor than the
// hasher's, or isn't a $2y$ hash.
pub fn (h Hasher) needs_rehash(hashed string) bool {
	if !hashed.starts_with('$2y$') {
		return true
	}
	return cost_of(hashed) or { return true } != h.cost()
}

// cost_of reads the cost factor of a bcrypt hash.
fn cost_of(hashed string) !int {
	if hashed.len < 7 || hashed[6] != `$` {
		return error('hash: not a bcrypt hash')
	}
	cost := hashed[4..6].int()
	if hashed[4..6] != '${cost:02}' {
		return error('hash: not a bcrypt hash')
	}
	return cost
}

// check reports whether a password matches a bcrypt hash: false when it
// doesn't, or when the hash isn't a bcrypt hash.
pub fn check(plain string, hashed string) bool {
	if !is_bcrypt(hashed) {
		return false
	}
	bcrypt.compare_hash_and_password(plain.bytes(), ('$2a$' + hashed[4..]).bytes()) or {
		return false
	}
	return true
}

// check_login checks a password for a login, where hashed is empty when
// no account has the name given. When hashed isn't a bcrypt hash, it does
// the work of a check before it returns false, so the time a response
// takes doesn't tell whether the account exists.
pub fn (h Hasher) check_login(plain string, hashed string) bool {
	if !is_bcrypt(hashed) {
		bcrypt.generate_from_password(plain[..if plain.len < max_bytes {
			plain.len
		} else {
			max_bytes
		}].bytes(), h.cost()) or {}
		return false
	}
	return check(plain, hashed)
}

fn is_bcrypt(hashed string) bool {
	return hashed.starts_with('$2y$') || hashed.starts_with('$2b$') || hashed.starts_with('$2a$')
}
