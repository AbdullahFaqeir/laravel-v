module rule

import context
import laravel.validation

// Ported from the Go port's rule/password_test.go.

struct PasswordForm {
	password string
}

fn validate_password(r validation.Rule, password string) map[string][]string {
	f := PasswordForm{
		password: password
	}
	errs := validation.validate(context.background(), &f, field(&f.password, r)) or {
		panic('validate(${password}) failed: ${err}')
	}
	mut got := map[string][]string{}
	for e in errs {
		got[e.field] = e.messages
	}
	return got
}

fn test_password_default_requires_8_characters() {
	assert validate_password(password, '1234567') == {
		'password': ['The password field must be at least 8 characters.']
	}
	assert validate_password(password, '12345678').len == 0
	assert validate_password(password, 'あいうえおかきく').len == 0
}

fn test_password_reports_every_missed_requirement_in_order() {
	strong := password.min(8).max(16).letters().mixed_case().numbers().symbols()
	assert validate_password(strong, '___') == {
		'password': [
			'The password field must be at least 8 characters.',
			'The password field must contain at least one uppercase and one lowercase letter.',
			'The password field must contain at least one letter.',
			'The password field must contain at least one number.',
		]
	}
	assert validate_password(strong, 'Abcdef1!').len == 0
	assert validate_password(strong, 'Abcdef1!Abcdef1!X') == {
		'password': ['The password field must not be greater than 16 characters.']
	}
}

fn test_password_unicode_classes_and_spaces_count_as_symbols() {
	strong := password.min(4).letters().mixed_case().numbers().symbols()
	assert validate_password(strong, 'Ää 1').len == 0
	// A newline separates lines, so lower case on line 1 and upper case on
	// line 2 don't mix.
	assert validate_password(password.min(3).mixed_case(), 'aa\nBB') == {
		'password': ['The password field must contain at least one uppercase and one lowercase letter.']
	}
}

fn test_password_custom_message_replaces_all_failures_once() {
	r := password.min(12).mixed_case().numbers().symbols().message('Choose a stronger :attribute.')
	assert validate_password(r, 'weak') == {
		'password': ['Choose a stronger password.']
	}
}

fn test_password_blank_value_is_skipped_without_required() {
	assert validate_password(password.min(12).symbols(), '').len == 0
}
