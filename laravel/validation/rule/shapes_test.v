module rule

import context
import laravel.validation

// Ported from the Go port's rule/shapes_test.go: list rules reach every
// item of fixed-size arrays and skip items under a value that failed to
// bind. Go's pointer arrays (*[2]Item) would be option arrays (?[2]Item)
// here, which V 0.5.2 can't compile in generic code, so those cases are
// left out.

struct ShapesInner {
	code string
}

fn (r &ShapesInner) rules() validation.Rules {
	return validation.rules_for(r, field(&r.code, required))
}

fn shapes_validate(rules validation.Rules, input validation.Input) validation.Errors {
	return validation.Validator{
		rules: rules
	}.validate(context.background(), input) or { panic(err) }
}

fn shapes_target[T](target &T, data string) map[string][]string {
	input := validation.data_of(data) or { panic(err) }
	return shapes_validate(validation.Rules{}, validation.Input{
		data:   input
		target: validation.target(target)
	}).to_map()
}

struct FixedArrayFields {
	codes [3]int
	ptrs  [3]?int
}

fn test_fixed_array_field_items_expand_unsubmitted_slots() {
	f := FixedArrayFields{
		codes: [1, 0, 0]!
		ptrs:  [?int(1), none, none]!
	}
	rules := validation.rules_for(&f, field(&f.codes, one_of(1, 2), required_keys('0', '1')),
		field(&f.ptrs, one_of(1, 2)))
	errs := shapes_validate(rules, validation.Input{
		data:   validation.data_of('{"codes": [1], "ptrs": [1]}') or { panic(err) }
		target: validation.target(&f)
	})
	assert errs.messages('codes').len == 2, '${errs.messages('codes')}'
	assert errs.messages('ptrs').len == 1, '${errs.messages('ptrs')}'
}

struct FixedArrayForm {
	items [2]ShapesInner
}

struct SometimesArrayForm {
	items validation.Sometimes[[2]ShapesInner]
}

fn test_a_fixed_size_array_expands_when_omitted_or_null() {
	want_both := {
		'items.0.code': ['The items.0.code field is required.']
		'items.1.code': ['The items.1.code field is required.']
	}
	// Omitted and null value arrays expand both slots.
	for data in ['{}', '{"items": null}'] {
		assert shapes_target(&FixedArrayForm{}, data) == want_both, data
	}
	// Sometimes skips when absent and expands when present.
	assert shapes_target(&SometimesArrayForm{}, '{}').len == 0
	sent := SometimesArrayForm{
		items: validation.Sometimes[[2]ShapesInner]{
			present: true
		}
	}
	assert shapes_target(&sent, '{"items": null}') == want_both
}

struct InvalidAncestorForm {
	items []int
}

fn test_an_invalid_ancestor_skips_the_childrens_each_rules() {
	f := InvalidAncestorForm{}
	rules := validation.rules_for(&f, field(&f.items, each(min(10))))
	errs := shapes_validate(rules, validation.Input{
		data:    validation.data_of('{"items": {"a": 1, "b": 2}}') or { panic(err) }
		target:  validation.target(&f)
		invalid: {
			'/items': validation.Failure{
				rule: 'list'
			}
		}
	})
	assert errs.to_map() == {
		'items': ['The items field must be a list.']
	}
}
