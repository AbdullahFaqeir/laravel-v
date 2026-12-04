// Spike 2: r.validate[T]() fills a struct from form input and checks
// Laravel-style pipe rules declared in field attributes, via $for reflection.
module main

import strconv

struct Request {
	input map[string]string
}

struct ValidationError {
	Error
	errors map[string][]string
}

fn (e ValidationError) msg() string {
	return 'The given data was invalid.'
}

fn (e ValidationError) code() int {
	return 422
}

// Validate declares Laravel-style pipe rules on an input field.
@[attribute]
struct Validate {
	rules string
}

// Input renames a field in form or JSON input.
@[attribute]
struct Input {
	name string
}

fn label(name string) string {
	return name.replace('_', ' ')
}

// check_rules runs string-level rules; type checks happen during binding.
fn check_rules(name string, present bool, raw string, rules string, mut errs map[string][]string) {
	for rule in rules.split('|') {
		parts := rule.split_nth(':', 2)
		r := parts[0]
		arg := if parts.len > 1 { parts[1] } else { '' }
		match r {
			'required' {
				if !present || raw.trim_space() == '' {
					errs[name] << 'The ${label(name)} field is required.'
					return
				}
			}
			'max' {
				if raw.runes().len > arg.int() {
					errs[name] << 'The ${label(name)} field must not be greater than ${arg} characters.'
				}
			}
			'min' {
				if raw.runes().len < arg.int() {
					errs[name] << 'The ${label(name)} field must be at least ${arg} characters.'
				}
			}
			'email' {
				if !raw.contains('@') || raw.starts_with('@') || raw.ends_with('@') {
					errs[name] << 'The ${label(name)} field must be a valid email address.'
				}
			}
			else {
				// Real implementation: unknown rules are rejected at startup.
				panic('unknown rule "${r}" on field ${name}')
			}
		}
	}
}

fn (r &Request) validate[T]() !T {
	mut out := T{}
	mut errs := map[string][]string{}
	$for field in T.fields {
		mut name := field.name
		mut rules := ''
		$for a in field.attributes {
			$if a is Validate {
				rules = a.rules
			} $else $if a is Input {
				name = a.name
			}
		}
		present := name in r.input
		raw := r.input[name] or { '' }
		before := errs[name] or { []string{} }.len
		if rules != '' {
			check_rules(name, present, raw, rules, mut errs)
		}
		after := errs[name] or { []string{} }.len
		if after == before && present && raw != '' {
			$if field.typ is string {
				out.$(field.name) = raw
			} $else $if field.typ is int {
				n := strconv.atoi(raw) or {
					errs[name] << 'The ${label(name)} field must be an integer.'
					0
				}
				out.$(field.name) = n
			} $else $if field.typ is bool {
				out.$(field.name) = raw in ['1', 'true', 'on', 'yes']
			} $else $if field.typ is ?string {
				out.$(field.name) = ?string(raw)
			}
		}
	}
	if errs.len > 0 {
		return ValidationError{
			errors: errs
		}
	}
	return out
}

struct StorePost {
	title     string  @[Validate(rules: 'required|max:20')]
	body      string  @[Validate(rules: 'required')]
	votes     int
	published bool
	subtitle  ?string @[Input(name: 'sub_title')]
}

fn test_valid_input_fills_struct() {
	r := Request{
		input: {
			'title':     'Hello'
			'body':      'World'
			'votes':     '7'
			'published': 'on'
			'sub_title': 'tag'
		}
	}
	form := r.validate[StorePost]() or { panic(err) }
	assert form.title == 'Hello'
	assert form.body == 'World'
	assert form.votes == 7
	assert form.published
	assert form.subtitle or { '' } == 'tag'
}

fn test_invalid_input_reports_all_errors() {
	r := Request{
		input: {
			'title': 'This title is far too long'
			'votes': 'abc'
		}
	}
	r.validate[StorePost]() or {
		assert err.code() == 422
		if err is ValidationError {
			assert err.errors['title'] == ['The title field must not be greater than 20 characters.']
			assert err.errors['body'] == ['The body field is required.']
			assert err.errors['votes'] == ['The votes field must be an integer.']
			return
		}
		assert false, 'expected ValidationError, got ${err}'
		return
	}
	assert false, 'expected failure'
}
