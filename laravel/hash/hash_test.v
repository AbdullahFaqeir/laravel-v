module hash

import context
import laravel.validation
import laravel.validation.rule

// The Go port's hash_test.go.

fn test_hashes_are_bcrypts_y() {
	hasher := Hasher{
		rounds: 5
	}
	hashed := hasher.make('secret')!
	assert hashed.starts_with('$2y$05$'), "the hash ${hashed} isn't a $2y$ hash with 5 rounds"
	assert check('secret', hashed) && !check('Secret', hashed)
	assert !hasher.needs_rehash(hashed) && Hasher{
		rounds: 6
	}.needs_rehash(hashed)
}

fn test_make_rejects_rounds_outside_the_bcrypt_range() {
	for rounds in [min_rounds - 1, max_rounds + 1] {
		if _ := Hasher{
			rounds: rounds
		}.make('secret')
		{
			assert false, 'make took ${rounds} rounds'
		}
	}
}

fn test_check_reads_hashes_from_other_bcrypt_libraries() {
	// Another bcrypt library hashed "password" as this.
	classic := '$2y$10$92IXUNpkjO0rOQ5byMi.Ye4oKoEa3Ro9llC/.og/at2.uheWG/igi'
	for hashed in [classic, '$2a$' + classic[4..], '$2b$' + classic[4..]] {
		assert check('password', hashed), 'check refuses the right password for ${hashed[..4]}'
	}
	for hashed in ['', 'password', r'$argon2id$v=19$m=65536,t=4,p=1$c29tZXNhbHQ$RdescudvJCsgt3ub+b+dWRWJTmaaJObG'] {
		assert !check('password', hashed), "check takes ${hashed}, which isn't a bcrypt hash"
	}
	assert Hasher{
		rounds: 10
	}.needs_rehash('$2a$' + classic[4..])
}

fn test_passwords_longer_than_bcrypt_reads_are_refused() {
	if _ := Hasher{
		rounds: 4
	}.make('a'.repeat(max_bytes + 1))
	{
		assert false, 'make hashed a password that is too long'
	} else {
		assert err is TooLong && err.code() == 422, err.msg()
	}
	Hasher{
		rounds: 4
	}.make('a'.repeat(max_bytes))!
}

fn test_check_login_refuses_a_missing_hash() {
	h := Hasher{
		rounds: 4
	}
	assert !h.check_login('password', '')
	assert h.check_login('password', h.make('password')!)
}

struct PasswordForm {
pub mut:
	password string
}

fn test_the_password_rule_counts_bytes() {
	mut f := PasswordForm{
		password: 'é'.repeat(37)
	}
	mut errs := validation.validate(context.background(), &f, rule.field(&f.password, password))!
	assert errs.messages('password') == ['The password field must not be greater than 72 bytes.']
	f.password = 'é'.repeat(36)
	errs = validation.validate(context.background(), &f, rule.field(&f.password, password))!
	assert errs.len == 0
	f.password = 'é'.repeat(40)
	errs = validation.validate(context.background(), &f, rule.field(&f.password, password.message('Too long.')))!
	assert errs.messages('password') == ['Too long.']
}
