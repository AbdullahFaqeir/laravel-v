module middleware

import laravel.validation
import laravel.web

// Input middleware, ported from the Go port's middleware/input.go.

const password_fields = ['password', 'password_confirmation', 'current_password']

// TrimStrings trims the spaces around every text value of the query and
// the body, as Laravel's middleware does, but for passwords and the fields
// (by dot path, such as user.name) listed in except.
pub struct TrimStrings {
pub:
	except []string
}

pub fn (m TrimStrings) handle(mut r web.Request, next web.Next) web.Response {
	except := m.except
	r.transform(fn [except] (key string, value validation.Value) validation.Value {
		if value !is string || is_password_field(key) || key in except {
			return value
		}
		return validation.Value(validation.trim_space(value as string))
	})
	return next(mut r)
}

fn is_password_field(key string) bool {
	leaf := key.all_after_last('.')
	return leaf in password_fields
}

// ConvertEmptyStrings turns every empty text value into null, but for the
// fields listed in except.
pub struct ConvertEmptyStrings {
pub:
	except []string
}

pub fn (m ConvertEmptyStrings) handle(mut r web.Request, next web.Next) web.Response {
	except := m.except
	r.transform(fn [except] (key string, value validation.Value) validation.Value {
		if value is string && value == '' && key !in except {
			return validation.null
		}
		return value
	})
	return next(mut r)
}
