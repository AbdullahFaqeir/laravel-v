module rule

import laravel.validation

// required needs a field present and not empty. Missing, null, text with
// nothing but spaces and empty lists or maps fail; zero and false pass.
pub const required = Check{
	name:        'required'
	is_implicit: true
	passes:      not_empty
}

// filled needs a field to have a value when the request has it. A missing
// field passes.
pub const filled = Check{
	name:        'filled'
	is_implicit: true
	passes:      fn (f validation.Field) bool {
		return !f.present || not_empty(f)
	}
}

// present needs the request to have the field, even null or empty.
pub const present = Check{
	name:        'present'
	is_implicit: true
	passes:      fn (f validation.Field) bool {
		return f.present
	}
}

// missing needs the request to leave the field out entirely; even null
// fails.
pub const missing = Check{
	name:        'missing'
	is_implicit: true
	passes:      fn (f validation.Field) bool {
		return !f.present
	}
}

// prohibited needs the field missing or empty. Unlike other presence
// rules, its failure doesn't stop the field's later rules.
pub const prohibited = Check{
	name:   'prohibited'
	passes: fn (f validation.Field) bool {
		return !not_empty(f)
	}
}

// accepted needs yes, on, 1, true or "true", such as a ticked terms of
// service box.
pub const accepted = Check{
	name:        'accepted'
	is_implicit: true
	passes:      fn (f validation.Field) bool {
		return f.value !is validation.Null && f.str() in ['yes', 'on', '1', 'true']
	}
}

// declined needs no, off, 0, false or "false".
pub const declined = Check{
	name:        'declined'
	is_implicit: true
	passes:      fn (f validation.Field) bool {
		return f.value !is validation.Null && f.str() in ['no', 'off', '0', 'false']
	}
}

fn not_empty(f validation.Field) bool {
	return !f.empty()
}
