module auth

import context
import laravel.validation

// current_password is a rule: the field must be the logged-in user's
// password, or it reports "The password is incorrect."; message changes
// that.
pub const current_password = CurrentPasswordRule{}

// CurrentPasswordRule is the rule of current_password.
pub struct CurrentPasswordRule {
	text string
}

// message returns a copy that reports text when the check fails.
pub fn (r CurrentPasswordRule) message(text string) CurrentPasswordRule {
	return CurrentPasswordRule{
		text: text
	}
}

pub fn (r CurrentPasswordRule) validate(ctx context.Context, f validation.Field) ! {
	mut c := current_of(ctx)
	if c.check_password(f.str()) {
		return
	}
	return validation.Failure{
		rule:    'current_password'
		message: r.text
	}
}
