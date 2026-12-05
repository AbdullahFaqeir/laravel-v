module rule

import context
import math
import time
import laravel
import laravel.laraveltest
import laravel.date as civil
import laravel.numeric as num
import laravel.validation

// These tests port the Go port's validation/rule/numbers_test.go.

struct Item {
	sku      string
	quantity int
	price    f64
	cost     f64
	tags     []string
}

// Status is Go's status, an int with a String method. A V enum reads as
// its name, so it stands for Go's plan as well.
enum Status {
	draft
	published
}

enum Plan {
	basic
	pro
}

struct Order {
	name         string
	bio          ?string
	age          int
	agree        bool
	tags         []string
	items        []Item
	delivery     string
	street       string
	password     string
	starts_on    string
	ends_on      string
	email        string
	anything     validation.Value
	minimum      int
	maximum      int
	confirmation string @[json: 'password_confirmation']
	status       Status
	plan         Plan
	first_name   string            @[json: 'firstName']
	preferences  map[string]string
}

fn order_rules(build fn (o &Order) []validation.FieldRules) validation.Rules {
	o := &Order{}
	return validation.rules_for(o, ...build(o))
}

fn must_validate(rules validation.Rules, input validation.Input) validation.Errors {
	return validation.Validator{
		rules: rules
	}.validate(context.background(), input) or { panic(err) }
}

// check binds data into a new Order and validates it against rules.
fn check(rules validation.Rules, data string) map[string][]string {
	mut o := Order{}
	return check_as(mut o, rules, data)
}

fn check_as[T](mut target T, rules validation.Rules, data string) map[string][]string {
	input := validation.data_of(data) or { panic(err) }
	bind_test(mut target, input)
	return must_validate(rules, validation.Input{
		data:   input
		target: validation.target(target)
	}).to_map()
}

// check_target validates a struct already bound against data, with its own
// rules.
fn check_target[T](target &T, data string) map[string][]string {
	input := validation.data_of(data) or { panic(err) }
	return must_validate(validation.Rules{}, validation.Input{
		data:   input
		target: validation.target(target)
	}).to_map()
}

struct RuleCase {
	name  string
	rules validation.Rules
	data  string
	want  map[string][]string
}

// max_int and min_int are C macros, so the fields take other names.
struct BigBounds {
	int_max     i64 @[json: 'max_int']
	int_min     i64 @[json: 'min_int']
	between_int i64
	size_int    i64
	mult_int    i64
	max_uint    u64
	max_dec     num.Decimal
	min_dec     num.Decimal
}

fn test_exact_numeric_bounds_avoid_f64_precision_loss() {
	mut f := BigBounds{}
	rules := validation.rules_for(&f, field(&f.int_max, max(i64(9007199254740992))), field(&f.int_min,
		min(i64(9007199254740993))), field(&f.between_int, between(i64(9007199254740992), i64(9007199254740994))),
		field(&f.size_int, size(i64(9007199254740993))), field(&f.mult_int, multiple_of(i64(9007199254740993))),
		field(&f.max_uint, max(u64(18446744073709551614))), field(&f.max_dec, max(100)), field(&f.min_dec,
		min(100)))
	f = BigBounds{
		int_max:     9007199254740993
		int_min:     9007199254740992
		between_int: 9007199254740995
		size_int:    9007199254740992
		mult_int:    9007199254740992
		max_uint:    18446744073709551615
		max_dec:     num.must_parse('100.00000000000000001')
		min_dec:     num.must_parse('99.99999999999999999')
	}
	assert must_validate(rules, validation.Input{
		target: validation.target(&f)
	}).to_map() == {
		'max_int':     ['The max int field must not be greater than 9007199254740992.']
		'min_int':     ['The min int field must be at least 9007199254740993.']
		'between_int': ['The between int field must be between 9007199254740992 and 9007199254740994.']
		'size_int':    ['The size int field must be 9007199254740993.']
		'mult_int':    ['The mult int field must be a multiple of 9007199254740993.']
		'max_uint':    ['The max uint field must not be greater than 18446744073709551614.']
		'max_dec':     ['The max dec field must not be greater than 100.']
		'min_dec':     ['The min dec field must be at least 100.']
	}
}

struct HugeForm {
	amount num.Decimal
	limit  num.Decimal
	cap    f64
}

fn test_decimals_past_the_range_of_f64() {
	f := HugeForm{}
	d400 := num.must_parse('1e400')
	d500 := num.must_parse('1e500')
	pass_rules := validation.rules_for(&f, field(&f.amount, numeric, min(0), lt(&f.limit), lte(&f.limit),
		gt(&f.cap), multiple_of(10)), field(&f.limit, gt(&f.amount), gte(&f.amount)))
	target := HugeForm{
		amount: d400
		limit:  d500
		cap:    100
	}
	assert must_validate(pass_rules, validation.Input{
		data:   validation.data_of('{"amount": "1e400", "limit": "1e500", "cap": 100.0}')!
		target: validation.target(&target)
	}).len == 0
	fail_rules := validation.rules_for(&f, field(&f.amount, max(100), between(0, 100), size(100),
		gt(&f.limit), gte(&f.limit)))
	errs := must_validate(fail_rules, validation.Input{
		data:   validation.data_of('{"amount": "1e400", "limit": "1e500"}')!
		target: validation.target(&target)
	})
	assert errs.messages('amount').len == 5
	assert errs.messages('amount')[3].contains('1e500')
	neg := HugeForm{
		amount: num.must_parse('-1e400')
		limit:  d400
	}
	assert must_validate(validation.rules_for(&f, field(&f.amount, max(0), lt(&f.limit))),
		validation.Input{
		data:   validation.data_of('{"amount": "-1e400", "limit": "1e400"}')!
		target: validation.target(&neg)
	}).len == 0
	// A struct alone holds decimals past 1.8e308 too.
	assert must_validate(pass_rules, validation.Input{
		target: validation.target(&target)
	}).len == 0
}

struct NonFiniteForm {
mut:
	a validation.Value
	b validation.Value
}

fn test_nan_and_infinity_are_not_numbers() {
	mut f := NonFiniteForm{}
	rules := validation.rules_for(&f, field(&f.a, numeric, min(0), max(100)), field(&f.b, gt(&f.a)))
	for bad in [validation.Value(math.nan()), math.inf(1), math.inf(-1), f32(math.nan()), f32(math.inf(1)),
		f32(math.inf(-1))] {
		assert validation.field_of(bad).number() == none
		f.a = bad
		f.b = validation.Value(10.0)
		errs := must_validate(rules, validation.Input{
			target: validation.target(&f)
		})
		assert errs.messages('a').len == 3
		assert errs.messages('b').len > 0
	}
}

struct TypedIntForm {
	signed   i64
	unsigned u64
	any_val  validation.Value
}

fn test_json_and_integer_take_decimals_and_f32() {
	ctx := context.background()
	for bad in [validation.Value(math.nan()), math.inf(1), math.inf(-1), f32(math.nan()), f32(math.inf(1)),
		f32(math.inf(-1))] {
		if _ := json.validate(ctx, validation.field_of(bad)) {
			assert false, 'json passed a value that is not finite'
		}
	}
	for good in [validation.Value(1.5), f32(1.5), i64(7), i64(42), u64(18446744073709551615),
		num.must_parse('12.34'), '{"ok":true}', true] {
		json.validate(ctx, validation.field_of(good)) or { assert false, '${good}' }
	}
	dec_field := validation.field_of(num.must_parse('12.50'))
	assert dec_field.number() or { 0 } == 12.5
	assert dec_field.size() or { 0 } == 12.5
	assert validation.field_of(num.must_parse('1e400')).number() == none
	assert validation.field_of(f32(3.5)).size() or { 0 } == 3.5
	assert validation.field_of(f32(math.nan())).size() == none

	f := TypedIntForm{}
	rules := validation.rules_for(&f, field(&f.signed, integer), field(&f.unsigned, integer),
		field(&f.any_val, integer))
	for c in [
		TypedIntForm{
			signed:   42
			unsigned: 9223372036854775808
			any_val:  num.must_parse('42.00')
		},
		TypedIntForm{
			signed:   42
			unsigned: 7
			any_val:  i64(99)
		},
		TypedIntForm{
			signed:   -5
			unsigned: 10
			any_val:  u64(12)
		},
		TypedIntForm{
			signed:   1
			unsigned: 2
			any_val:  f32(7)
		},
	] {
		assert must_validate(rules, validation.Input{
			target: validation.target(&c)
		}).len == 0
	}
	for bad in [validation.Value(num.must_parse('9223372036854775808')), num.must_parse('9007199254740993.0000000000000001'),
		num.must_parse('18446744073709551616'), num.must_parse('1.5'), f32(42.5), f32(math.nan()),
		f32(math.inf(1)), u64(9223372036854775808)] {
		row := TypedIntForm{
			any_val: bad
		}
		assert must_validate(rules, validation.Input{
			target: validation.target(&row)
		}).messages('any_val').len > 0
	}
}

struct PrimitiveForm {
	json_str    string
	json_bad    string
	json_int    int
	json_true   bool
	json_false  bool
	json_float  f64
	int_ok      string
	int_bad_lead string
	int_bad_frac string
	start_date  string
	end_date    string
	same_date   string
	start_ts    string
	end_ts      string
	past_date   string
	future_date string
	big_odd_str string
}

fn test_plain_types_work_across_all_rules() {
	client := laraveltest.new(laravel.Options{}, laraveltest.Setup{})
	defer {
		client.close()
	}
	client.travel_to(time.new(time.Time{
		year:  2026
		month: 6
		day:   15
		hour:  12
	}))
	f := PrimitiveForm{
		json_str:     '{"ok":true}'
		json_bad:     '{bad'
		json_int:     42
		json_true:    true
		json_false:   false
		json_float:   1.5
		int_ok:       '42'
		int_bad_lead: '042'
		int_bad_frac: '42.5'
		start_date:   '2026-06-10'
		end_date:     '2026-06-20'
		same_date:    '2026-06-10'
		start_ts:     '2026-06-10T10:00:00Z'
		end_ts:       '2026-06-20T10:00:00Z'
		past_date:    '2026-06-01'
		future_date:  '2026-06-30'
		big_odd_str:  '9007199254740993'
	}
	rules := validation.rules_for(&f, field(&f.json_str, json), field(&f.json_bad, json), field(&f.json_int,
		json), field(&f.json_true, json), field(&f.json_false, json), field(&f.json_float, json),
		field(&f.int_ok, integer), field(&f.int_bad_lead, integer), field(&f.int_bad_frac, integer),
		field(&f.start_date, date, before(&f.end_date), before_or_equal(&f.same_date), date_equals(&f.same_date)),
		field(&f.end_date, date, after(&f.start_date), after_or_equal(&f.start_date)), field(&f.start_ts,
		date_time, before(&f.end_ts)), field(&f.end_ts, date_time, after(&f.start_ts)), field(&f.past_date,
		before_today, today_or_before), field(&f.future_date, after_today, today_or_after),
		field(&f.big_odd_str, multiple_of(2)))
	errs := validation.Validator{
		rules: rules
	}.validate(client.context(), validation.Input{
		target: validation.target(&f)
	})!
	mut failed := errs.map(it.field)
	failed.sort()
	assert failed == ['big_odd_str', 'int_bad_frac', 'int_bad_lead', 'json_bad', 'json_false']
}

struct LinkForm {
	link string
}

fn test_url_fails_an_empty_host_and_a_malformed_domain() {
	for raw in ['http://:80', 'http://:', 'http://user@:', 'https://user:pass@:443/path', 'http://...',
		'http://foo..bar', 'http://-example.com', 'http://example-.com', 'http://.'] {
		f := LinkForm{
			link: raw
		}
		errs := must_validate(validation.rules_for(&f, field(&f.link, url)), validation.Input{
			data:   {
				'link': validation.Value(raw)
			}
			target: validation.target(&f)
		})
		assert errs.messages('link').len > 0, raw
	}
}

struct NameNote {
	name string
	note string
}

fn test_message_wraps_when() {
	f := NameNote{}
	rules := validation.rules_for(&f, field(&f.name, message(when(true, required), 'custom required')),
		field(&f.note, message(when(false, required), 'should not run')))
	errs := must_validate(rules, validation.Input{
		data:   map[string]validation.Value{}
		target: validation.target(&f)
	})
	assert errs.messages('name') == ['custom required']
	assert errs.messages('note').len == 0
}

struct ItemsRaw {
mut:
	items []validation.Value
	raw   string
}

fn test_huge_exponents_and_go_only_number_syntax_are_refused() {
	mut f := ItemsRaw{}
	rules := validation.rules_for(&f, field(&f.items, each(distinct, max(100))), field(&f.raw,
		numeric))
	for bad in ['1e1000000000', '1/2', '1_000', '0x1p10'] {
		f.items = [validation.Value(bad), 1.0]
		f.raw = bad
		errs := must_validate(rules, validation.Input{
			target: validation.target(&f)
		})
		assert errs.messages('raw').len > 0, bad
	}
}

struct RateForm {
	rate  f64
	count int
	ok    f64
}

fn test_one_of_reads_decimal_text_against_bound_numbers() {
	f := RateForm{
		rate:  1.0
		count: 1
		ok:    1.0
	}
	rules := validation.rules_for(&f, field(&f.rate, not_one_of('1.0')), field(&f.count, not_one_of('1.0')),
		field(&f.ok, one_of('1.0')))
	errs := must_validate(rules, validation.Input{
		data:   validation.data_of('{"rate": 1.0, "count": 1.0, "ok": 1.0}')!
		target: validation.target(&f)
	})
	assert errs.messages('rate').len > 0 && errs.messages('count').len > 0
	assert errs.messages('ok').len == 0
}

struct TagsCodes {
	tags  []string
	codes []string
}

fn test_message_wraps_each_and_when_each_keeping_labels() {
	f := TagsCodes{}
	rules := validation.rules_for(&f, field(&f.tags, message(each(required).label('tag'), 'Provide :attribute.')),
		field(&f.codes, message(when(true, each(min(3))), 'Each code needs 3 chars.')))
	errs := must_validate(rules, validation.Input{
		data:   validation.data_of('{"tags": [""], "codes": ["ab"]}')!
		target: validation.target(&f)
	})
	assert errs.messages('tags.0') == ['Provide tag.']
	assert errs.messages('codes.0') == ['Each code needs 3 chars.']
}

struct RawText {
mut:
	raw  string
	text validation.Value
}

fn test_integer_refuses_text_with_more_than_one_sign() {
	mut f := RawText{}
	rules := validation.rules_for(&f, field(&f.raw, integer), field(&f.text, integer))
	for bad in ['-------0', '-+-+0', '++0', '--0', '--1', '+-1'] {
		f.raw, f.text = bad, validation.Value(bad)
		errs := must_validate(rules, validation.Input{
			target: validation.target(&f)
		})
		assert errs.messages('raw').len > 0 && errs.messages('text').len > 0, bad
	}
	for good in ['0', '-0', '+0', '42', '+42'] {
		f.raw, f.text = good, validation.Value(good)
		assert must_validate(rules, validation.Input{
			target: validation.target(&f)
		}).len == 0, good
	}
}

struct MantissaForm {
	amount validation.Value
	price  num.Decimal
	limit  num.Decimal
}

fn test_huge_mantissas_are_refused_quickly() {
	f := MantissaForm{
		amount: '0.' + '9'.repeat(1500)
		price:  num.must_parse('10.00')
		limit:  num.must_parse('10.000')
	}
	rules := validation.rules_for(&f, field(&f.amount, min(1), multiple_of(1)), field(&f.price,
		gte(&f.limit), lte(&f.limit)))
	started := time.now()
	errs := must_validate(rules, validation.Input{
		target: validation.target(&f)
	})
	assert time.since(started) < 500 * time.millisecond
	assert errs.messages('amount').len == 1
	if _ := num.parse('0.' + '9'.repeat(1500)) {
		assert false
	}
	assert errs.messages('price').len == 0
}
// bind_test_value fills a struct from request data the way the Go port's
// tests do: what fits binds, what doesn't is left out.
fn bind_test_value(r validation.Ref, val validation.Value) {
	if val is validation.Null || !r.is_valid() {
		return
	}
	s := r.shape
	match s.kind {
		.sometimes {
			unsafe {
				*(&bool(validation.at(r.ptr, s.present_offset))) = true
			}
			bind_test_value(validation.Ref{
				ptr:   r.ptr
				shape: s.elem
			}, val)
		}
		.pointer {
			fresh := s.elem.alloc()
			s.put(r.ptr, fresh)
			bind_test_value(validation.Ref{
				ptr:   fresh
				shape: s.elem
			}, val)
		}
		.option {
			fresh := s.elem.alloc()
			bind_test_value(validation.Ref{
				ptr:   fresh
				shape: s.elem
			}, val)
			s.put(r.ptr, fresh)
		}
		.timestamp {
			if val is time.Time {
				s.store(r.ptr, val)
			} else if t := validation.parse_timestamp(validation.field_of(val).str()) {
				s.store(r.ptr, t)
			}
		}
		.civil_date {
			if val is civil.Date {
				s.store(r.ptr, val)
			} else if d := civil.parse(validation.field_of(val).str()) {
				s.store(r.ptr, d)
			}
		}
		.decimal {
			if val is num.Decimal {
				s.store(r.ptr, val)
			} else if d := num.parse(validation.field_of(val).str()) {
				s.store(r.ptr, d)
			}
		}
		.dynamic {
			s.store(r.ptr, val)
		}
		.iface {
			if val is validation.File {
				s.store(r.ptr, val)
			}
		}
		.text {
			if val is string {
				s.store(r.ptr, val)
			}
		}
		.boolean {
			if b := validation.parse_bool(val) {
				s.store(r.ptr, b)
			}
		}
		.signed, .enumeration {
			if n := validation.parse_int(val, '') {
				if s.kind == .enumeration || fits_signed(n, s.bits) {
					s.store(r.ptr, n)
				}
			} else if val is string && s.kind == .enumeration {
				for e in s.enum_values {
					if e.name == val {
						s.store(r.ptr, e.number)
					}
				}
			}
		}
		.unsigned {
			u := validation.parse_uint(val, '')
			if u.ok && !u.negative && (s.bits == 64 || u.value < (u64(1) << s.bits)) {
				s.store(r.ptr, u.value)
			}
		}
		.float {
			if n := validation.field_of(val).number() {
				if s.bits == 64 || (n <= 3.4028234663852886e38 && n >= -3.4028234663852886e38) {
					s.store(r.ptr, n)
				}
			}
		}
		.list {
			if val is []validation.Value {
				s.list_resize(r.ptr, val.len)
				for i, item in val {
					bind_test_value(validation.Ref{
						ptr:   s.list_at(r.ptr, i)
						shape: s.elem
					}, item)
				}
			}
		}
		.array {
			if val is []validation.Value {
				for i := 0; i < val.len && i < s.len; i++ {
					bind_test_value(validation.Ref{
						ptr:   validation.at(r.ptr, i * s.elem.size)
						shape: s.elem
					}, val[i])
				}
			}
		}
		.dict {
			if val is map[string]validation.Value {
				s.map_init(r.ptr)
				for k, item in val {
					fresh := s.elem.alloc()
					bind_test_value(validation.Ref{
						ptr:   fresh
						shape: s.elem
					}, item)
					s.map_put(r.ptr, k, fresh)
				}
			}
		}
		.structure {
			if val is map[string]validation.Value {
				for f in s.named {
					raw := val[f.name] or { continue }
					bind_test_value(validation.Ref{
						ptr:   validation.at(r.ptr, f.offset)
						shape: f.shape
					}, raw)
				}
			}
		}
		else {}
	}
}

fn fits_signed(n i64, bits int) bool {
	if bits >= 64 {
		return true
	}
	limit := i64(1) << (bits - 1)
	return n >= -limit && n < limit
}

// bind_test binds request data, written as JSON, into target.
fn bind_test[T](mut target T, data map[string]validation.Value) {
	bind_test_value(validation.ref_of(target), validation.Value(data))
}
