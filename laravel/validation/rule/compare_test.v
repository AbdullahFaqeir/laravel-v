module rule

import context
import time
import laravel.numeric as num
import laravel.validation

// Ported from the Go port's rule/compare_test.go: comparison, membership
// and distinct rules compare the values a struct holds. V has no netip.Addr
// and no text unmarshalers, so those cases are left out; V's times carry no
// zone, so Go's two zones of one instant are two times of one instant.

fn compare_validate(rules validation.Rules, input validation.Input) validation.Errors {
	return validation.Validator{
		rules: rules
	}.validate(context.background(), input) or { panic(err) }
}

fn compare_target[T](target &T, data string) map[string][]string {
	input := validation.data_of(data) or { panic(err) }
	return compare_validate(validation.Rules{}, validation.Input{
		data:   input
		target: validation.target(target)
	}).to_map()
}

fn utc_time(text string) time.Time {
	t := time.parse_rfc3339(text) or { panic(err) }
	return time.unix_nanosecond(t.unix(), t.nanosecond)
}

struct CoercedRulesForm {
	from_id i64
	to_id   i64
	flag_a  bool
	flag_b  bool
	start   time.Time
	end     time.Time
	ids     []int
	flags   []bool
	code    int
	active  bool
	amount  num.Decimal
}

fn (f &CoercedRulesForm) rules() validation.Rules {
	return validation.rules_for(f, field(&f.to_id, different(&f.from_id)), field(&f.flag_b,
		different(&f.flag_a)), field(&f.end, different(&f.start)), field(&f.ids, doesnt_contain(1),
		each(distinct)), field(&f.flags, doesnt_contain(true), each(distinct)), field(&f.code,
		not_one_of(1)), field(&f.active, not_one_of(true)), field(&f.amount, not_one_of(10)))
}

fn test_coerced_bound_values_match_comparison_membership_and_distinct_rules() {
	target := CoercedRulesForm{
		from_id: 42
		to_id:   42
		flag_a:  true
		flag_b:  true
		start:   utc_time('2026-01-01T13:00:00+01:00')
		end:     utc_time('2026-01-01T12:00:00Z')
		ids:     [1, 1, 1]
		flags:   [true, true, true]
		code:    1
		active:  true
		amount:  num.must_parse('10.00')
	}
	got := compare_target(&target, '{"from_id": 42.0, "to_id": "+42", "flag_a": true, "flag_b": "yes", "start": "2026-01-01T13:00:00+01:00", "end": "2026-01-01T12:00:00Z", "ids": ["1", "01", "+1"], "flags": ["yes", "on", "TRUE"], "code": "01", "active": "on", "amount": "10.00"}')
	for name in ['to_id', 'flag_b', 'end', 'ids', 'ids.0', 'ids.1', 'ids.2', 'flags', 'flags.0',
		'flags.1', 'flags.2', 'code', 'active', 'amount'] {
		assert (got[name] or { []string{} }).len > 0, 'expected ${name} to fail, got ${got}'
	}
}

enum PtrRole {
	guest
	admin
	member
}

struct RoleForm {
	role  PtrRole
	other PtrRole
	roles []PtrRole
}

fn test_enums_in_not_in_contains_and_doesnt_contain() {
	f := RoleForm{}
	not_in_rules := validation.rules_for(&f, field(&f.role, not_one_of(PtrRole.admin)), field(&f.roles,
		doesnt_contain(PtrRole.admin)))
	in_rules := validation.rules_for(&f, field(&f.role, one_of(PtrRole.guest, PtrRole.member)),
		field(&f.roles, contains(PtrRole.admin).message('Must include :values.')))

	// "admin" fails not_one_of(admin) and doesnt_contain(admin).
	bound_admin := RoleForm{
		role:  .admin
		roles: [.guest, .admin]
	}
	mut errs := compare_validate(not_in_rules, validation.Input{
		data:   validation.data_of('{"role": "admin", "roles": ["guest", "admin"]}') or { panic(err) }
		target: validation.target(&bound_admin)
	})
	assert errs.messages('role').len > 0, '${errs}'
	roles := errs.messages('roles')
	assert roles.len > 0 && roles[0].contains('admin'), '${roles}'

	// A safe role passes not_one_of and doesnt_contain, and passes one_of
	// while failing contains(admin).
	bound_member := RoleForm{
		role:  .member
		roles: [.guest]
	}
	errs = compare_validate(not_in_rules, validation.Input{
		data:   validation.data_of('{"role": "member", "roles": ["guest"]}') or { panic(err) }
		target: validation.target(&bound_member)
	})
	assert errs.len == 0, '${errs}'
	errs = compare_validate(in_rules, validation.Input{
		data:   validation.data_of('{"role": "member", "roles": ["guest"]}') or { panic(err) }
		target: validation.target(&bound_member)
	})
	assert errs.messages('role').len == 0, '${errs}'
	member_roles := errs.messages('roles')
	assert member_roles.len > 0 && member_roles[0].contains('admin'), '${member_roles}'

	// Checking the struct alone does the same.
	errs = compare_validate(not_in_rules, validation.Input{
		target: validation.target(&bound_admin)
	})
	assert errs.messages('role').len > 0 && errs.messages('roles').len > 0, '${errs}'

	// same compares enums by name.
	same_rules := validation.rules_for(&f, field(&f.role, same(&f.other)))
	same_target := RoleForm{
		role:  .admin
		other: .admin
	}
	errs = compare_validate(same_rules, validation.Input{
		data:   validation.data_of('{"role": "admin", "other": "admin"}') or { panic(err) }
		target: validation.target(&same_target)
	})
	assert errs.len == 0, '${errs}'
}

struct CompareRecord {
	meta  string
	extra map[string]int
	price num.Decimal
	at    time.Time
	id    ?int
}

struct CompareRecordForm {
	items []CompareRecord
	a     CompareRecord
	b     CompareRecord
}

fn test_records_compare_by_every_field_with_canonical_values() {
	p1 := num.must_parse('10.00')
	p2 := num.must_parse('10')
	t1 := utc_time('2026-01-01T00:00:00Z')
	t2 := utc_time('2026-01-01T02:00:00+02:00')
	data := '{"items": [{"price": "10.00", "at": "2026-01-01T00:00:00Z", "id": 7}, {"price": "10", "at": "2026-01-01T02:00:00+02:00", "id": 7}], "a": {"price": "10.00", "at": "2026-01-01T00:00:00Z", "id": 7}, "b": {"price": "10", "at": "2026-01-01T02:00:00+02:00", "id": 7}}'
	first := CompareRecord{
		meta:  'x'
		extra: {
			'k': 1
		}
		price: p1
		at:    t1
		id:    7
	}
	second := CompareRecord{
		meta:  'x'
		extra: {
			'k': 1
		}
		price: p2
		at:    t2
		id:    7
	}
	// Equal fields, with canonically equal numbers and times: duplicates.
	same_target := CompareRecordForm{
		items: [first, second]
		a:     first
		b:     second
	}
	rules := validation.rules_for(&same_target, field(&same_target.items, each(distinct)),
		field(&same_target.a, different(&same_target.b)))
	mut errs := compare_validate(rules, validation.Input{
		data:   validation.data_of(data) or { panic(err) }
		target: validation.target(&same_target)
	})
	assert errs.messages('items.0').len > 0 && errs.messages('items.1').len > 0
		&& errs.messages('a').len > 0, '${errs}'

	// A field the request didn't send still tells them apart.
	other := CompareRecord{
		...second
		meta: 'y'
	}
	diff_target := CompareRecordForm{
		items: [first, other]
		a:     first
		b:     other
	}
	diff_rules := validation.rules_for(&diff_target, field(&diff_target.items, each(distinct)),
		field(&diff_target.a, different(&diff_target.b)))
	errs = compare_validate(diff_rules, validation.Input{
		data:   validation.data_of(data) or { panic(err) }
		target: validation.target(&diff_target)
	})
	assert errs.len == 0, '${errs}'
}
