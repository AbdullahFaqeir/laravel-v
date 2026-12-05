module rule

import context
import laravel.container
import laravel.unicode
import laravel.validation

// password checks a password against the application's password policy,
// at least 8 characters unless the application sets one:
//
//	rule.field(&f.password, rule.required, rule.password, rule.confirmed)
//
// min, max, letters, mixed_case, numbers and symbols set the requirements
// for one field, or build the application's policy.
pub const password = PasswordRule{
	defaults: true
}

// PasswordRule is the rule password returns. A password that misses more
// than one requirement reports a message for each, unless message replaces
// them with one.
pub struct PasswordRule {
	defaults   bool
	min        int
	max        int
	letters    bool
	mixed_case bool
	numbers    bool
	symbols    bool
	text       string
}

// PasswordPolicy is the application's password policy, which password
// follows when a field sets no requirements of its own. Register one in
// the container to change it.
pub struct PasswordPolicy {
pub:
	rule PasswordRule
}

// min returns a copy needing at least n characters, and at least 1.
pub fn (p PasswordRule) min(n int) PasswordRule {
	return PasswordRule{
		...p
		defaults: false
		min:      if n < 1 { 1 } else { n }
	}
}

// max returns a copy allowing at most n characters, when n is above 0.
pub fn (p PasswordRule) max(n int) PasswordRule {
	return PasswordRule{
		...p
		defaults: false
		max:      if n < 0 { 0 } else { n }
	}
}

// letters returns a copy needing at least one letter.
pub fn (p PasswordRule) letters() PasswordRule {
	return PasswordRule{
		...p
		defaults: false
		letters:  true
	}
}

// mixed_case returns a copy needing an upper and a lower case letter.
pub fn (p PasswordRule) mixed_case() PasswordRule {
	return PasswordRule{
		...p
		defaults:   false
		mixed_case: true
	}
}

// numbers returns a copy needing at least one number.
pub fn (p PasswordRule) numbers() PasswordRule {
	return PasswordRule{
		...p
		defaults: false
		numbers:  true
	}
}

// symbols returns a copy needing at least one symbol, punctuation mark or
// space.
pub fn (p PasswordRule) symbols() PasswordRule {
	return PasswordRule{
		...p
		defaults: false
		symbols:  true
	}
}

// message returns a copy that reports text when any requirement fails.
pub fn (p PasswordRule) message(text string) PasswordRule {
	return PasswordRule{
		...p
		text: text
	}
}

// validate checks f against the requirements, the application's own for
// password.
pub fn (p PasswordRule) validate(ctx context.Context, f validation.Field) ! {
	effective := p.resolve(ctx)
	value := f.value
	if value !is string {
		return validation.Failure{
			rule:    'string'
			message: effective.text
		}
	}
	txt := value as string
	min_len := if effective.min <= 0 { 8 } else { effective.min }
	length := validation.rune_count(txt)
	mut failures := []validation.Failure{}
	if length < min_len {
		failures << validation.Failure{
			rule:    'min.string'
			replace: {
				'min': min_len.str()
			}
		}
	}
	if effective.max > 0 && length > effective.max {
		failures << validation.Failure{
			rule:    'max.string'
			replace: {
				'max': effective.max.str()
			}
		}
	}
	if effective.mixed_case && !has_mixed_case(txt) {
		failures << validation.Failure{
			rule: 'password.mixed'
		}
	}
	if effective.letters && !has_letter(txt) {
		failures << validation.Failure{
			rule: 'password.letters'
		}
	}
	if effective.symbols && !has_symbol(txt) {
		failures << validation.Failure{
			rule: 'password.symbols'
		}
	}
	if effective.numbers && !has_number(txt) {
		failures << validation.Failure{
			rule: 'password.numbers'
		}
	}
	if failures.len == 0 {
		return
	}
	if effective.text != '' {
		return validation.Failure{
			rule:    'password'
			message: effective.text
		}
	}
	return validation.Failures{
		failures: failures
	}
}

fn (p PasswordRule) resolve(ctx context.Context) PasswordRule {
	if !p.defaults {
		return p
	}
	if mut services := container.from(ctx) {
		if policy := services.built[PasswordPolicy]() {
			if p.text != '' {
				return PasswordRule{
					...policy.rule
					text: p.text
				}
			}
			return policy.rule
		}
	}
	return PasswordRule{
		min:  8
		text: p.text
	}
}

fn has_letter(s string) bool {
	for r in validation.runes_of(s) {
		if unicode.is_letter(r) {
			return true
		}
	}
	return false
}

fn has_mixed_case(s string) bool {
	mut lower, mut upper := false, false
	for r in validation.runes_of(s) {
		if r == `\n` {
			lower, upper = false, false
			continue
		}
		if unicode.is_lower(r) {
			lower = true
		} else if unicode.is_upper(r) {
			upper = true
		}
		if lower && upper {
			return true
		}
	}
	return false
}

fn has_number(s string) bool {
	for r in validation.runes_of(s) {
		if unicode.is_number(r) {
			return true
		}
	}
	return false
}

fn has_symbol(s string) bool {
	for r in validation.runes_of(s) {
		if unicode.is_separator(r) || unicode.is_symbol(r) || unicode.is_punct(r) {
			return true
		}
	}
	return false
}
