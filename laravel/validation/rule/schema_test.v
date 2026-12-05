module rule

import context
import laravel.validation

// Ported from the Go port's rule/schema_test.go: the embedding cases V can
// express. V has no pointer or interface embeds, nor a type-only mode, and
// the cases that expect a panic can't run in a V test. V puts embedded
// structs first.

// check_target validates a struct already bound against data, with its own
// rules.
fn check_target[T](target &T, data string) map[string][]string {
	input := validation.data_of(data) or { panic(err) }
	return validation.Validator{}.validate(context.background(), validation.Input{
		data:   input
		target: validation.target(target)
	}) or { panic(err) }.to_map()
}

struct CallCounter {
mut:
	n int
}

const embedded_rule_calls = &CallCounter{}

struct EmbeddedAddress {
	street string
	city   string
}

fn (a &EmbeddedAddress) rules() validation.Rules {
	mut calls := unsafe { embedded_rule_calls }
	calls.n++
	return validation.rules_for(a, field(&a.street, required), field(&a.city, required, alpha))
}

struct EmbeddedContact {
	email string
}

fn (c &EmbeddedContact) rules() validation.Rules {
	return validation.rules_for(c, field(&c.email, required, email))
}

struct EmbeddedLevel1 {
	EmbeddedAddress
	region string
}

fn (l &EmbeddedLevel1) rules() validation.Rules {
	return validation.rules_for(l, field(&l.region, required))
}

struct CustomerWithOwnRules {
	EmbeddedAddress
	name string
}

fn (c &CustomerWithOwnRules) rules() validation.Rules {
	return validation.rules_for(c, field(&c.name, required))
}

struct CustomerInheritingRules {
	EmbeddedAddress
	name string
}

struct CustomerTwoEmbeds {
	EmbeddedAddress
	EmbeddedContact
}

struct CustomerMultiLevel {
	EmbeddedLevel1
}

struct CustomerShadowingCity {
	EmbeddedAddress
	city int
}

fn (c &CustomerShadowingCity) rules() validation.Rules {
	return validation.rules_for(c, field(&c.city, min(10)))
}

fn test_embedded_rules_run_alongside_outer_rules() {
	target := CustomerWithOwnRules{}
	assert check_target(&target, '{}') == {
		'name':   ['The name field is required.']
		'street': ['The street field is required.']
		'city':   ['The city field is required.']
	}
}

fn test_promoted_rules_from_an_embedded_struct_run_exactly_once() {
	mut calls := unsafe { embedded_rule_calls }
	calls.n = 0
	target := CustomerInheritingRules{}
	assert check_target(&target, '{}') == {
		'street': ['The street field is required.']
		'city':   ['The city field is required.']
	}
	assert embedded_rule_calls.n == 1
}

fn test_two_embedded_structs_both_run_their_rules() {
	target := CustomerTwoEmbeds{
		EmbeddedAddress: EmbeddedAddress{
			city: '123'
		}
		EmbeddedContact: EmbeddedContact{
			email: 'not-an-email'
		}
	}
	assert check_target(&target, '{"city": "123", "email": "not-an-email"}') == {
		'street': ['The street field is required.']
		'city':   ['The city field must only contain letters.']
		'email':  ['The email field must be a valid email address.']
	}
}

fn test_multi_level_embedding_runs_rules_at_every_level() {
	target := CustomerMultiLevel{}
	assert check_target(&target, '{}') == {
		'street': ['The street field is required.']
		'city':   ['The city field is required.']
		'region': ['The region field is required.']
	}
}

fn test_an_outer_field_shadowing_an_embedded_one_skips_its_embedded_rules() {
	target := CustomerShadowingCity{
		EmbeddedAddress: EmbeddedAddress{
			street: 'Main'
		}
		city:            20
	}
	assert check_target(&target, '{"street": "Main", "city": 20.0}').len == 0
	target2 := CustomerShadowingCity{
		city: 5
	}
	assert check_target(&target2, '{"city": 5.0}') == {
		'street': ['The street field is required.']
		'city':   ['The city field must be at least 10.']
	}
}
