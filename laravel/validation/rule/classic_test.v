module rule

import context
import math
import os
import laravel.numeric as num
import laravel.validation

// These tests port the Go port's classic_test.go: the fixtures in testdata
// hold the errors Laravel's PHP framework reports for each rule and input,
// as the request decoder sees the input. Each test builds the same rules in
// V and compares every field's messages.

struct Fixture {
	data validation.Value
}

fn (f Fixture) get(key string) validation.Value {
	v, _ := validation.child_of(f.data, key)
	return v
}

fn (f Fixture) text(key string) string {
	v := f.get(key)
	return if v is string { v } else { '' }
}

fn (f Fixture) list(key string) []validation.Value {
	v := f.get(key)
	return if v is []validation.Value { v } else { []validation.Value{} }
}

fn (f Fixture) texts(key string) []string {
	return f.list(key).map(it.text())
}

fn (f Fixture) input() map[string]validation.Value {
	v := f.get('input')
	return if v is map[string]validation.Value { v } else { map[string]validation.Value{} }
}

fn (f Fixture) nullable() bool {
	v := f.get('nullable')
	return v is bool && v
}

fn (f Fixture) expected() map[string][]string {
	mut errors := f.get('expected_errors')
	if errors !is map[string]validation.Value {
		errors = f.get('errors')
	}
	mut out := map[string][]string{}
	if errors is map[string]validation.Value {
		for field, messages in errors {
			if messages is []validation.Value {
				out[field] = messages.map(it.text())
			}
		}
	}
	return out
}

// request_number reads a number as a request does: an f64, or an i64 for a
// whole number an f64 can't hold exactly. float reports a number written as
// PHP writes a float that it turns into other text, such as 1.0, which PHP
// reads as "1" and a request as 1.
fn request_number(raw string) (validation.Value, bool) {
	if n := validation.atoi(raw) {
		if n > i64(1) << 53 || n < -(i64(1) << 53) {
			return validation.Value(n), false
		}
	}
	number := validation.parse_float(raw) or { 0 }
	digits := raw.trim_left('-').replace('.', '').trim('0')
	is_float := raw.contains_any('.eE')
		&& (validation.format_float(number, `f`, 64) != raw || digits.len > 14)
	return validation.Value(number), is_float
}

// renumber puts each number of a fixture back as a request reads it, and
// reports a float PHP reads differently from a request.
fn renumber(v validation.Value, ptr string, numbers map[string]string, mut float FloatSeen) validation.Value {
	match v {
		f64 {
			raw := numbers[ptr] or { return v }
			value, is_float := request_number(raw)
			if is_float {
				float.seen = true
			}
			return value
		}
		[]validation.Value {
			mut out := []validation.Value{cap: v.len}
			for i, item in v {
				out << renumber(item, validation.append_token(ptr, i.str()), numbers, mut float)
			}
			return out
		}
		map[string]validation.Value {
			mut out := map[string]validation.Value{}
			for k, item in v {
				out[k] = renumber(item, validation.append_token(ptr, k), numbers, mut float)
			}
			return out
		}
		else {
			return v
		}
	}
}

// fixtures returns the cases of a fixture file, without those whose input
// has a float that PHP reads differently from a request.
fn fixtures(name string) []Fixture {
	source := os.read_file(os.join_path(@DIR, 'testdata', name + '.json')) or { panic(err) }
	mut numbers := map[string]string{}
	all := validation.decode_json_numbers(source, mut numbers) or { panic(err) }
	mut cases := []Fixture{}
	if all is []validation.Value {
		for i, item in all {
			ptr := '/${i}'
			mut ignored := FloatSeen{}
			mut float := FloatSeen{}
			mut data := renumber(item, ptr, numbers, mut ignored)
			input, _ := validation.child_of(item, 'input')
			renumbered := renumber(input, ptr + '/input', numbers, mut float)
			if float.seen {
				continue
			}
			if data is map[string]validation.Value {
				mut d := map[string]validation.Value{}
				for k, v in data {
					d[k] = v
				}
				d['input'] = renumbered
				data = validation.Value(d)
			}
			cases << Fixture{
				data: data
			}
		}
	}
	return cases
}

struct FloatSeen {
mut:
	seen bool
}

struct Classic {
	field string
	rules validation.Rules
	run   fn (map[string]validation.Value, validation.Rules) validation.Errors = unsafe { nil }
}

// check compares each fixture's errors with the errors of the rules build
// returns for it; build returns false to skip a case whose rule V can't
// express.
//
// Rules skip a null field unless they are implicit, as though every field
// were nullable, so a case that sends null for a field that isn't nullable
// is skipped.
fn check_fixtures(name string, build fn (f Fixture) ?Classic) {
	mut failures := []string{}
	mut ran := 0
	for f in fixtures(name) {
		c := build(f) or { continue }
		value := f.input()[c.field] or { validation.Value(validation.Null{}) }
		if c.field in f.input() && value is validation.Null && !f.nullable() {
			continue
		}
		ran++
		got := c.run(f.input(), c.rules).to_map()
		if got != f.expected() {
			failures << '${validation.to_json(f.data)}\n    want ${f.expected()}\n    got  ${got}'
		}
	}
	assert ran > 0, 'no cases of ${name} ran'
	assert failures.len == 0, '${failures.len} of ${ran} cases of ${name} differ:\n' +
		failures[..math.min(failures.len, 15)].join('\n')
}

// run_classic binds input into a new T as the Go port's tests do, with the
// mismatches web binding would report, and validates it.
fn run_classic[T](input map[string]validation.Value, rules validation.Rules) validation.Errors {
	mut target := T{}
	invalid := bind_classic(mut target, input)
	return validation.Validator{
		rules: rules
	}.validate(context.background(), validation.Input{
		data:    input
		target:  validation.target(&target)
		invalid: invalid
	}) or { panic(err) }
}

fn bind_classic[T](mut target T, input map[string]validation.Value) map[string]validation.Failure {
	mut invalid := map[string]validation.Failure{}
	s := validation.shape_of[T]()
	for f in s.named {
		value := input[f.name] or { continue }
		if value is validation.Null {
			continue
		}
		p := validation.at(voidptr(target), f.offset)
		ptr := validation.append_token('', f.name)
		match f.shape.kind {
			.decimal {
				if value is string && validation.trim_space(value) == '' {
					continue
				}
				raw := match value {
					string, f64, f32, i64, u64, num.Decimal { validation.field_of(value).str() }
					else {
						invalid[ptr] = validation.Failure{
							rule: 'numeric'
						}
						continue
					}
				}
				if dec := num.parse(validation.trim_space(raw)) {
					f.shape.store(p, dec)
				} else {
					invalid[ptr] = validation.Failure{
						rule: 'numeric'
					}
				}
			}
			.dynamic {
				f.shape.store(p, value)
			}
			.text {
				if value is string {
					f.shape.store(p, value)
				} else {
					invalid[ptr] = validation.Failure{
						rule: 'string'
					}
				}
			}
			.float {
				if value is string && validation.trim_space(value) == '' {
					continue
				}
				if n := validation.field_of(value).number() {
					f.shape.store(p, n)
				} else {
					invalid[ptr] = validation.Failure{
						rule: 'numeric'
					}
				}
			}
			else {}
		}
	}
	return invalid
}

fn number_arg(v validation.Value) f64 {
	return validation.field_of(v).number() or { 0 }
}

fn integer_arg(v validation.Value) int {
	return int(number_arg(v))
}

struct CatalogText {
	test_value string
}

struct CatalogAny {
	test_value validation.Value
	other      validation.Value
}

fn labels_of(f Fixture) map[string]string {
	mut labels := map[string]string{}
	v := f.get('labels')
	if v is map[string]validation.Value {
		for k, label in v {
			labels[k] = label.text()
		}
	}
	return labels
}

fn catalog_rule(f Fixture, s &CatalogAny) ?validation.Rule {
	args := f.list('args')
	match f.text('rule') {
		'filled' {
			return filled
		}
		'present' {
			return present
		}
		'missing' {
			return missing
		}
		'prohibited' {
			return prohibited
		}
		'accepted' {
			return accepted
		}
		'declined' {
			return declined
		}
		'required' {
			return required
		}
		'string' {
			return text
		}
		'confirmed' {
			return confirmed
		}
		'ascii' {
			return ascii
		}
		'alpha' {
			return alpha
		}
		'alpha_dash' {
			return alpha_dash
		}
		'alpha_num' {
			return alpha_num
		}
		'lowercase' {
			return lowercase
		}
		'uppercase' {
			return uppercase
		}
		'hex_color' {
			return hex_color
		}
		'ip' {
			return ip
		}
		'ipv4' {
			return ipv4
		}
		'ipv6' {
			return ipv6
		}
		'mac_address' {
			return mac_address
		}
		'json' {
			return json
		}
		'uuid' {
			return uuid
		}
		'ulid' {
			return ulid
		}
		'base64' {
			return base64
		}
		'digits' {
			return digits(integer_arg(args[0]))
		}
		'min_digits' {
			return min_digits(integer_arg(args[0]))
		}
		'max_digits' {
			return max_digits(integer_arg(args[0]))
		}
		'digits_between' {
			return digits_between(integer_arg(args[0]), integer_arg(args[1]))
		}
		'same', 'different' {
			// A map has no order, so two objects with the same fields in
			// another order are the same here.
			if f.input()['test_value'] or { validation.null } is map[string]validation.Value {
				return none
			}
			if f.text('rule') == 'same' {
				return same(&s.other)
			} else {
				return different(&s.other)
			}
		}
		'starts_with' {
			return starts_with(...f.texts('args'))
		}
		'ends_with' {
			return ends_with(...f.texts('args'))
		}
		'doesnt_start_with' {
			return doesnt_start_with(...f.texts('args'))
		}
		'doesnt_end_with' {
			return doesnt_end_with(...f.texts('args'))
		}
		'one_of' {
			return one_of(...f.texts('args'))
		}
		'not_one_of' {
			return not_one_of(...f.texts('args'))
		}
		'accepted_if', 'declined_if', 'present_if', 'present_unless', 'present_with',
		'present_with_all', 'missing_if', 'missing_unless', 'missing_with', 'missing_with_all',
		'required_if', 'required_unless', 'required_if_accepted', 'required_if_declined',
		'required_with', 'required_with_all', 'required_without', 'required_without_all',
		'prohibited_if', 'prohibited_unless', 'prohibited_if_accepted', 'prohibited_if_declined',
		'prohibits' {
			// Conditional rules are written with rule.when in V.
			return none
		}
		else {
			panic('unknown fixture rule ${f.text('rule')}')
		}
	}
	return none
}

fn test_catalog_matches_classic() {
	check_fixtures('catalog', fn (f Fixture) ?Classic {
		args := f.list('args')
		labels := labels_of(f)
		match f.text('rule') {
			'min_length', 'max_length' {
				s := CatalogText{}
				limit := number_arg(args[0])
				r := if f.text('rule') == 'min_length' { min(limit) } else { max(limit) }
				return Classic{
					field: 'test_value'
					rules: validation.rules_for(&s, field(&s.test_value, text, r).label(labels['test_value'] or {
						''
					}))
					run:   run_classic[CatalogText]
				}
			}
			else {}
		}
		s := CatalogAny{}
		r := catalog_rule(f, &s)?
		return Classic{
			field: 'test_value'
			rules: validation.rules_for(&s, field(&s.test_value, r).label(labels['test_value'] or {
				''
			}), field(&s.other).label(labels['other'] or { '' }))
			run:   run_classic[CatalogAny]
		}
	})
}

struct CompareInput {
	maximum num.Decimal
	minimum num.Decimal
}

fn test_comparisons_match_classic() {
	check_fixtures('comparisons', fn (f Fixture) ?Classic {
		s := CompareInput{}
		r := match f.text('rule') {
			'gt' { gt(&s.minimum) }
			'gte' { gte(&s.minimum) }
			'lt' { lt(&s.minimum) }
			else { lte(&s.minimum) }
		}
		return Classic{
			field: 'maximum'
			rules: validation.rules_for(&s, field(&s.maximum, r).label('Maximum price'), field(&s.minimum).label('Minimum price'))
			run:   run_classic[CompareInput]
		}
	})
}

struct QuantityInput {
	quantity f64
}

// fixture_bound reads a numeric bound; a bound written past f64's precision
// can't be a V number.
fn fixture_bound(v validation.Value) ?f64 {
	if v is string {
		n := validation.parse_float(v)?
		if validation.format_float(n, `f`, 64) != v {
			return none
		}
		return n
	}
	return number_arg(v)
}

fn test_numeric_bounds_match_classic() {
	check_fixtures('numeric', fn (f Fixture) ?Classic {
		args := f.list('args')
		low := fixture_bound(args[0])?
		r := match f.text('rule') {
			'min_value' {
				min(low)
			}
			'max_value' {
				max(low)
			}
			else {
				high := fixture_bound(args[1])?
				between(low, high)
			}
		}
		s := QuantityInput{}
		return Classic{
			field: 'quantity'
			rules: validation.rules_for(&s, field(&s.quantity, r).label('Quantity'))
			run:   run_classic[QuantityInput]
		}
	})
}

struct AmountInput {
	amount validation.Value
}

fn test_decimals_match_classic() {
	check_fixtures('decimals', fn (f Fixture) ?Classic {
		args := f.list('args')
		r := if f.text('rule') == 'multiple_of' {
			multiple_of(number_arg(args[0]))
		} else if args.len == 1 {
			decimal(integer_arg(args[0]))
		} else {
			decimal_between(integer_arg(args[0]), integer_arg(args[1]))
		}
		s := AmountInput{}
		return Classic{
			field: 'amount'
			rules: validation.rules_for(&s, field(&s.amount, r).label('Amount'))
			run:   run_classic[AmountInput]
		}
	})
}

struct ValueInput {
	value validation.Value
}

fn test_membership_matches_classic() {
	check_fixtures('membership', fn (f Fixture) ?Classic {
		r := if f.text('rule') == 'doesnt_contain' {
			doesnt_contain(...f.texts('values'))
		} else {
			contains(...f.texts('values'))
		}
		s := ValueInput{}
		return Classic{
			field: 'value'
			rules: validation.rules_for(&s, field(&s.value, r).label('Values'))
			run:   run_classic[ValueInput]
		}
	})
}

fn test_shapes_match_classic() {
	check_fixtures('shapes', fn (f Fixture) ?Classic {
		value := f.input()['value'] or { validation.null }
		object_len := if value is map[string]validation.Value { value.len } else { 0 }
		mut r := match f.text('rule') {
			'list' {
				// Like Go's map, V's keeps no order the rule may read, so
				// it can't tell {"1":…,"0":…}, which isn't a list, from
				// {"0":…,"1":…}, which is.
				if object_len > 1 {
					return none
				}
				list
			}
			'allowed_keys' {
				// The keys :unexpected names can't follow the request's
				// order when there are several.
				if object_len > 1 && f.text('message') != '' {
					return none
				}
				allowed_keys(...f.texts('keys'))
			}
			else {
				required_keys(...f.texts('keys'))
			}
		}
		if f.text('message') != '' {
			r = r.message(f.text('message'))
		}
		s := ValueInput{}
		return Classic{
			field: 'value'
			rules: validation.rules_for(&s, field(&s.value, r).label('Preferences'))
			run:   run_classic[ValueInput]
		}
	})
}

fn pattern_rule(f Fixture) Check {
	argument := f.get('argument')
	return match f.text('rule') {
		'regex' { regex(argument as string) }
		'not_regex' { not_regex(argument as string) }
		else { if argument is validation.Null { uuid } else { uuid_version(integer_arg(argument)) } }
	}
}

fn test_patterns_match_classic() {
	check_fixtures('patterns', fn (f Fixture) ?Classic {
		r := pattern_rule(f)
		s := ValueInput{}
		return Classic{
			field: 'value'
			rules: validation.rules_for(&s, field(&s.value, r).label('Value'))
			run:   run_classic[ValueInput]
		}
	})
}

struct ContactInput {
	contact validation.Value
}

fn test_addresses_match_classic() {
	check_fixtures('addresses', fn (f Fixture) ?Classic {
		mut r := email
		if f.text('rule') == 'url' {
			schemes := f.texts('schemes')
			r = if schemes.len > 0 { url_schemes(...schemes) } else { url }
		}
		s := ContactInput{}
		return Classic{
			field: 'contact'
			rules: validation.rules_for(&s, field(&s.contact, r).label('Contact address'))
			run:   run_classic[ContactInput]
		}
	})
}

struct DateInput {
	event_date validation.Value
	starts_on  validation.Value
}

fn test_dates_match_classic() {
	check_fixtures('dates', fn (f Fixture) ?Classic {
		s := DateInput{}
		r := match f.text('rule') {
			'date' { date }
			'after' { after(&s.starts_on) }
			'after_or_equal' { after_or_equal(&s.starts_on) }
			'before' { before(&s.starts_on) }
			else { before_or_equal(&s.starts_on) }
		}
		return Classic{
			field: 'event_date'
			rules: validation.rules_for(&s, field(&s.event_date, r).label('Event date'), field(&s.starts_on).label('Start date'))
			run:   run_classic[DateInput]
		}
	})
}

struct DateTimeInput {
	event_time validation.Value
	starts_at  validation.Value
}

fn test_date_times_match_classic() {
	check_fixtures('datetime', fn (f Fixture) ?Classic {
		s := DateTimeInput{}
		mut rules := [validation.Rule(bail), date_time]
		match f.text('rule') {
			'after' { rules << after(&s.starts_at) }
			'after_or_equal' { rules << after_or_equal(&s.starts_at) }
			'before' { rules << before(&s.starts_at) }
			'before_or_equal' { rules << before_or_equal(&s.starts_at) }
			else {}
		}
		return Classic{
			field: 'event_time'
			rules: validation.rules_for(&s, field(&s.event_time, ...rules).label('Event time'),
				field(&s.starts_at).label('Start time'))
			run:   run_classic[DateTimeInput]
		}
	})
}
