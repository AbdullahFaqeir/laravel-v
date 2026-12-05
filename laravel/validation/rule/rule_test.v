module rule

import context
import io
import time
import laravel
import laravel.laraveltest
import laravel.date as civil
import laravel.numeric as num
import laravel.validation

// These tests port the Go port's validation/rule/rule_test.go.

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

fn test_rules() {
	cases := [
		RuleCase{
			name:  'required fails missing, null, and blank values'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.name, required), field_named("bio", required), field(&o.email, required)]
			})
			data:  '{"bio": null, "email": "   "}'
			want:  {
				'name':  ['The name field is required.']
				'bio':   ['The bio field is required.']
				'email': ['The email field is required.']
			}
		},
		RuleCase{
			name:  'required passes zero and false'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.age, required), field(&o.agree, required)]
			})
			data:  '{"age": 0.0, "agree": false}'
		},
		RuleCase{
			name:  'other rules skip a missing or null field'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field_named('bio', max(3)), field(&o.email, email)]
			})
			data:  '{"bio": null}'
		},
		RuleCase{
			name:  'max measures text in characters, not bytes'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.name, max(5))]
			})
			data:  '{"name": "héllo"}'
		},
		RuleCase{
			name:  'max measures a number field by its value, even from a form'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.age, max(120)), field(&o.name, max(2))]
			})
			data:  '{"age": "150", "name": "150"}'
			want:  {
				'age':  ['The age field must not be greater than 120.']
				'name': ['The name field must not be greater than 2 characters.']
			}
		},
		RuleCase{
			name:  "min counts a list's items"
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.tags, min(2))]
			})
			data:  '{"tags": ["go"]}'
			want:  {
				'tags': ['The tags field must have at least 2 items.']
			}
		},
		RuleCase{
			name:  'a field of type Value is measured by its value'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.anything, max(3))]
			})
			data:  '{"anything": 10.0}'
			want:  {
				'anything': ['The anything field must not be greater than 3.']
			}
		},
		RuleCase{
			name:  'each over no items checks nothing'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.tags, each(required))]
			})
			data:  '{}'
		},
		RuleCase{
			name:  'every rule that fails reports, until a presence rule fails'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.name, min(5), alpha), field(&o.email, required, email)]
			})
			data:  '{"name": "ab1"}'
			want:  {
				'name':  ['The name field must be at least 5 characters.',
					'The name field must only contain letters.']
				'email': ['The email field is required.']
			}
		},
		RuleCase{
			name:  "bail stops at the field's first failure"
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.name, bail, min(5), alpha)]
			})
			data:  '{"name": "ab1"}'
			want:  {
				'name': ['The name field must be at least 5 characters.']
			}
		},
		RuleCase{
			name:  'when applies rules only when true, including bail'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.street, when(true, required)),
					field(&o.name, when(false, bail), min(5), alpha),
					field(&o.email, when(false, required))]
			})
			data:  '{"name": "ab1"}'
			want:  {
				'street': ['The street field is required.']
				'name':   ['The name field must be at least 5 characters.',
					'The name field must only contain letters.']
			}
		},
		RuleCase{
			name:  'confirmed compares with the _confirmation field'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.password, confirmed)]
			})
			data:  '{"password": "secret", "password_confirmation": "secrets"}'
			want:  {
				'password': ['The password field confirmation does not match.']
			}
		},
		RuleCase{
			name:  'distinct marks every repeated item'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.tags, each(distinct))]
			})
			data:  '{"tags": ["go", "php", "go"]}'
			want:  {
				'tags.0': ['The tags.0 field has a duplicate value.']
				'tags.2': ['The tags.2 field has a duplicate value.']
			}
		},
		RuleCase{
			name:  'in checks every item of a list'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.tags, one_of('go', 'rust'))]
			})
			data:  '{"tags": ["go", "php"]}'
			want:  {
				'tags': ['The selected tags is invalid.']
			}
		},
		RuleCase{
			name:  'in compares an enum by the value bound from a number'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.status, one_of(Status.draft, Status.published))]
			})
			data:  '{"status": 1.0}'
		},
		RuleCase{
			name:  'in compares an enum by its name'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.plan, one_of(Plan.basic, Plan.pro))]
			})
			data:  '{"plan": "pro"}'
		},
		RuleCase{
			name:  "dates compare with another field's"
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.ends_on, date, after(&o.starts_on))]
			})
			data:  '{"starts_on": "2026-03-01", "ends_on": "2026-02-28"}'
			want:  {
				'ends_on': ['The ends on field must be a date after starts on.']
			}
		},
		RuleCase{
			name:  "date rejects a day that doesn't exist"
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.starts_on, date)]
			})
			data:  '{"starts_on": "2026-02-29"}'
			want:  {
				'starts_on': ['The starts on field must be a valid date.']
			}
		},
		RuleCase{
			name:  'gte compares numbers by value'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.maximum, gte(&o.minimum))]
			})
			data:  '{"minimum": "10", "maximum": "9"}'
			want:  {
				'maximum': ['The maximum field must be greater than or equal to 10.']
			}
		},
		RuleCase{
			name:  'email rejects a display name'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.email, email)]
			})
			data:  '{"email": "Taylor <taylor@example.com>"}'
			want:  {
				'email': ['The email field must be a valid email address.']
			}
		},
		RuleCase{
			name:  'starts with lists the prefixes'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.name, starts_with('+1', '+44'))]
			})
			data:  '{"name": "+33 1"}'
			want:  {
				'name': ['The name field must start with one of the following: +1, +44.']
			}
		},
		RuleCase{
			name:  'decimal counts places'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.anything, decimal(2))]
			})
			data:  '{"anything": "9.9"}'
			want:  {
				'anything': ['The anything field must have 2 decimal places.']
			}
		},
		RuleCase{
			name:  "numeric fails text that isn't a finite number"
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.anything, numeric), field(&o.name, numeric)]
			})
			data:  '{"anything": "Infinity", "name": "NaN"}'
			want:  {
				'anything': ['The anything field must be a number.']
				'name':     ['The name field must be a number.']
			}
		},
		RuleCase{
			name:  'integer passes text with white space around a whole number, as binding does'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.anything, integer), field(&o.name, integer),
					field(&o.email, integer)]
			})
			data:  '{"anything": " 42", "name": "\\t42\\n", "email": "4 2"}'
			want:  {
				'email': ['The email field must be an integer.']
			}
		},
		RuleCase{
			name:  "integer fails leading zeros and numbers past i64, as PHP's filter_var does"
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.anything, each(integer))]
			})
			data:  '{"anything": ["0", "-0", "+42", "-7", "042", "00", "-042", 1e20, 42.0]}'
			want:  {
				'anything.4': ['The anything.4 field must be an integer.']
				'anything.5': ['The anything.5 field must be an integer.']
				'anything.6': ['The anything.6 field must be an integer.']
				'anything.7': ['The anything.7 field must be an integer.']
			}
		},
		RuleCase{
			name:  'a camel case path reads as lowercase words'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.first_name, required), field(&o.starts_on, required)]
			})
			data:  '{}'
			want:  {
				'firstName': ['The first name field is required.']
				'starts_on': ['The starts on field is required.']
			}
		},
		RuleCase{
			name:  "allowed keys fails a key it doesn't list"
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.preferences, allowed_keys('theme', 'locale'))]
			})
			data:  '{"preferences": {"theme": "dark", "admin": "1"}}'
			want:  {
				'preferences': ['The preferences field must only contain the following keys: theme, locale.']
			}
		},
		RuleCase{
			name:  'required keys fails without every key, and allowed keys passes a subset'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.preferences, allowed_keys('theme', 'locale'), required_keys('theme'))]
			})
			data:  '{"preferences": {"locale": "en"}}'
			want:  {
				'preferences': ['The preferences field must contain entries for: theme.']
			}
		},
		RuleCase{
			name:  "a prohibited rule that fails doesn't stop the field's later rules"
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.email, prohibited, email), field(&o.password, missing, email)]
			})
			data:  '{"email": "abc", "password": "abc"}'
			want:  {
				'email':    ['The email field is prohibited.',
					'The email field must be a valid email address.']
				'password': ['The password field must be missing.']
			}
		},
		RuleCase{
			name:  'a field shows each message once'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.name, max(3), max(3)), field(&o.tags, each(max(3), max(3)))]
			})
			data:  '{"name": "Taylor", "tags": ["toolong"]}'
			want:  {
				'name':   ['The name field must not be greater than 3 characters.']
				'tags.0': ['The tags.0 field must not be greater than 3 characters.']
			}
		},
		RuleCase{
			name:  'accepted passes a checked box'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.agree, accepted)]
			})
			data:  '{"agree": "on"}'
		},
		RuleCase{
			name:  'date_format takes Go layouts and names them in its message'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.starts_on, date_format('02/01/2006', '2006-01-02')),
					field(&o.ends_on, date_format('02/01/2006', '2006-01-02')),
					field(&o.street, date_format('Jan _2 15:04'))]
			})
			data:  '{"starts_on": "29/02/2024", "ends_on": "29/02/2023", "street": "Feb  3 09:30"}'
			want:  {
				'ends_on': ['The ends on field must match the format 02/01/2006, 2006-01-02.']
			}
		},
		RuleCase{
			name:  'date_format fails text that parses but formats otherwise'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.starts_on, date_format('02/01/2006')), field(&o.age, date_format('2006'))]
			})
			data:  '{"starts_on": "1/02/2024", "age": 2024}'
			want:  {
				'starts_on': ['The starts on field must match the format 02/01/2006.']
				'age':       ['The age field must match the format 2006.']
			}
		},
		RuleCase{
			name:  'timezone takes IANA names and UTC, not Local or links that Go lacks'
			rules: order_rules(fn (o &Order) []validation.FieldRules {
				return [field(&o.name, timezone), field(&o.street, timezone),
					field(&o.delivery, timezone), field(&o.email, timezone), field_named('bio', timezone)]
			})
			data:  '{"name": "America/Chicago", "street": "UTC", "delivery": "Local", "email": "america/chicago", "bio": "Etc/GMT+5"}'
			want:  {
				'delivery': ['The delivery field must be a valid timezone.']
				'email':    ['The email field must be a valid timezone.']
			}
		},
	]
	for c in cases {
		got := check(c.rules, c.data)
		assert got == c.want, c.name
	}
}

struct OrderedItem {
	sku      string
	quantity int
}

fn (i &OrderedItem) rules() validation.Rules {
	return validation.rules_for(i, field(&i.quantity, min(1)), field(&i.sku, required))
}

struct OrderedOrder {
	name  string
	items []OrderedItem
	email string
}

fn (o &OrderedOrder) rules() validation.Rules {
	return validation.rules_for(o, field(&o.email, required), field(&o.name, required))
}

fn test_fields_are_ordered_like_the_struct() {
	target := OrderedOrder{
		items: []OrderedItem{len: 11}
	}
	failed := must_validate(validation.Rules{}, validation.Input{
		target: validation.target(&target)
	})
	paths := failed.map(it.field)
	// items.10 follows items.9, and quantity follows sku as in the struct.
	assert paths[..4].join(',') == 'name,items.0.sku,items.0.quantity,items.1.sku'
	assert paths[paths.len - 3..].join(',') == 'items.10.sku,items.10.quantity,email'
}

struct LabeledItem {
	sku  string
	tags []string
}

fn (i &LabeledItem) rules() validation.Rules {
	return validation.rules_for(i, field(&i.sku, required.message('Item #:position needs a SKU.')),
		field(&i.tags, each(required.message("Tag #:position can't be blank.")).label('tag')))
}

struct LabeledOrder {
	name  string
	items []LabeledItem
	email string
}

fn (o &LabeledOrder) rules() validation.Rules {
	return validation.rules_for(o, field(&o.name, required.message('Tell us your name.'),
		min(3)), field(&o.email, required).label('email address'))
}

fn test_messages_and_labels_replace_the_defaults() {
	target := LabeledOrder{
		items: [LabeledItem{}, LabeledItem{
			tags: ['', 'go']
		}]
	}
	failed := must_validate(validation.Rules{}, validation.Input{
		data:   validation.data_of('{"items": [{}, {"tags": [null, "go"]}]}')!
		target: validation.target(&target)
	})
	assert failed == validation.Errors([
		validation.FieldError{
			field:    'name'
			messages: ['Tell us your name.']
		},
		validation.FieldError{
			field:    'items.0.sku'
			messages: ['Item #1 needs a SKU.']
		},
		validation.FieldError{
			field:    'items.1.sku'
			messages: ['Item #2 needs a SKU.']
		},
		validation.FieldError{
			field:    'items.1.tags.0'
			messages: ["Tag #1 can't be blank."]
		},
		validation.FieldError{
			field:    'email'
			messages: ['The email address field is required.']
		},
	])
}

struct ImportedUser {
	name  string
	email string
}

fn (u &ImportedUser) rules() validation.Rules {
	return validation.rules_for(u, field(&u.name, required.message('Every row needs a name.')),
		field(&u.email, required).label('email address'))
}

fn test_a_validator_reads_the_rules_of_its_target() {
	user := ImportedUser{}
	input := validation.Input{
		target: validation.target(&user)
	}
	assert must_validate(validation.Rules{}, input).to_map() == {
		'name':  ['Every row needs a name.']
		'email': ['The email address field is required.']
	}
	// A validator's own rules replace the target's.
	u := ImportedUser{}
	assert must_validate(validation.rules_for(&u, field(&u.email, required).label('work email')),
		input) == validation.Errors([
		validation.FieldError{
			field:    'email'
			messages: ['The work email field is required.']
		},
	])
}

struct Batch {
	title string
	owner ImportedUser
}

struct Row {
	name     string
	email    string
	confirm  string
	internal string
}

struct BrokenError {
	Error
}

fn (e BrokenError) msg() string {
	return 'db offline'
}

fn test_validate_checks_structs_directly() {
	ctx := context.background()
	u := ImportedUser{}
	assert validation.validate(ctx, &u)!.to_map() == {
		'name':  ['Every row needs a name.']
		'email': ['The email address field is required.']
	}
	valid := ImportedUser{
		name:  'Taylor'
		email: 'taylor@laravel.com'
	}
	assert validation.validate(ctx, &valid)!.len == 0

	// Fields given to validate replace the root's rules; nested rules
	// still run.
	assert validation.validate(ctx, &u, field(&u.email, required).label('work email'))!.to_map() == {
		'email': ['The work email field is required.']
	}
	b := Batch{}
	failed := validation.validate(ctx, &b, field(&b.title, required))!
	assert failed.map(it.field) == ['title', 'owner.name', 'owner.email']
	assert failed.to_map() == {
		'title':       ['The title field is required.']
		'owner.name':  ['Every row needs a name.']
		'owner.email': ['The email address field is required.']
	}

	// Rules given to validate check a struct of no type of its own.
	r := Row{
		email:   'not-an-email'
		confirm: 'other@example.com'
	}
	assert validation.validate(ctx, &r, field(&r.name, required), field(&r.email, required,
		email), field(&r.confirm, same(&r.email)))! == validation.Errors([
		validation.FieldError{
			field:    'name'
			messages: ['The name field is required.']
		},
		validation.FieldError{
			field:    'email'
			messages: ['The email field must be a valid email address.']
		},
		validation.FieldError{
			field:    'confirm'
			messages: ['The confirm field must match email.']
		},
	])

	// An error other than a Failure stops validation.
	o := Order{
		name: 'x'
	}
	if _ := validation.validate(ctx, &o, field(&o.name, func(fn (ctx context.Context, f validation.Field) ! {
		return BrokenError{}
	})))
	{
		assert false, 'validate passed a broken rule'
	} else {
		assert err.msg() == 'validation: name: db offline'
	}
}

fn test_allowed_keys_names_the_unexpected_keys() {
	o := Order{
		preferences: {
			'theme': 'dark'
			'admin': '1'
			'root':  '1'
		}
	}
	failed := must_validate(validation.rules_for(&o, field(&o.preferences, allowed_keys('theme').message('Unknown :attribute: :unexpected.'))),
		validation.Input{
		target: validation.target(&o)
	})
	assert failed.messages('preferences') == ['Unknown preferences: admin, root.']
}

fn test_custom_rules_and_the_message_wrapper() {
	reserved := func(fn (ctx context.Context, f validation.Field) ! {
		if f.str() == 'admin' {
			return f.fail('The :attribute is reserved.')
		}
	})
	got := check(order_rules(fn [reserved] (o &Order) []validation.FieldRules {
		return [field(&o.name, reserved), field(&o.email, message(reserved, 'Pick a different :attribute.'))]
	}), '{"name": "admin", "email": "admin"}')
	assert got == {
		'name':  ['The name is reserved.']
		'email': ['Pick a different email.']
	}
	o := Order{
		name: 'x'
	}
	failing := func(fn (ctx context.Context, f validation.Field) ! {
		return error('the coupon service is down')
	})
	if _ := validation.Validator{
		rules: validation.rules_for(&o, field(&o.name, failing))
	}.validate(context.background(), validation.Input{
		target: validation.target(&o)
	})
	{
		assert false
	} else {
		assert err.msg() == 'validation: name: the coupon service is down'
	}
}

fn test_distinct_checks_a_long_list_quickly() {
	mut tags := []string{len: 20000, init: '"${index}"'}
	tags[tags.len - 1] = '"0"'
	started := time.now()
	got := check(order_rules(fn (o &Order) []validation.FieldRules {
		return [field(&o.tags, each(distinct))]
	}), '{"tags": [${tags.join(',')}]}')
	assert got == {
		'tags.0':     ['The tags.0 field has a duplicate value.']
		'tags.19999': ['The tags.19999 field has a duplicate value.']
	}
	assert time.since(started) < 10 * time.second
}

struct Schedule {
	later    string
	from     string
	earlier  string
	until    string
	until_at string
	text     string
}

fn test_today_rules_compare_with_the_applications_date_in_utc() {
	client := laraveltest.new(laravel.Options{}, laraveltest.Setup{})
	defer {
		client.close()
	}
	// 23:30 in Chicago is already the 16th in UTC.
	client.travel_to(time.new(time.Time{
		year:   2026
		month:  3
		day:    16
		hour:   5
		minute: 30
	}))
	mut s := Schedule{}
	rules := validation.rules_for(&s, field(&s.later, after_today), field(&s.from, today_or_after),
		field(&s.earlier, before_today), field(&s.until, today_or_before), field(&s.until_at,
		today_or_before), field(&s.text, date, after_today))
	s = Schedule{
		later:    '2026-03-16'
		from:     '2026-03-16'
		earlier:  '2026-03-16'
		until:    '2026-03-17'
		until_at: '2026-03-16T01:00:00+02:00'
		text:     'tomorrow'
	}
	mut failed := validation.Validator{
		rules: rules
	}.validate(client.context(), validation.Input{
		target: validation.target(&s)
	})!
	assert failed.to_map() == {
		'later':   ['The later field must be a date after today.']
		'earlier': ['The earlier field must be a date before today.']
		'until':   ['The until field must be a date before or equal to today.']
		'text':    ['The text field must be a valid date.', 'The text field must be a date after today.']
	}
	s = Schedule{
		later:   '2026-03-17'
		from:    '2026-03-15'
		earlier: '2026-03-15'
		until:   '2026-03-16'
	}
	failed = validation.Validator{
		rules: rules
	}.validate(client.context(), validation.Input{
		target: validation.target(&s)
	})!
	assert failed.len == 1
	assert failed.messages('from') == ['The from field must be a date after or equal to today.']
}

struct RangeInput {
	starts_on string
	starts_at string
	ends_on   string
	ends_at   string
	local_at  string
	bad       validation.Value
}

fn test_date_comparisons_need_two_values_of_one_kind() {
	mut s := RangeInput{}
	rules := validation.rules_for(&s, field(&s.ends_on, after(&s.starts_on)), field(&s.ends_at,
		after_or_equal(&s.starts_on)), field(&s.local_at, after(&s.starts_at)), field(&s.bad,
		before(&s.starts_on)))
	got := check_as(mut s, rules, '{
		"starts_on": "2026-03-01",
		"starts_at": "2026-03-01T09:00:00-05:00",
		"ends_on":   "2026-03-02",
		"ends_at":   "2026-03-02T00:00:00Z",
		"local_at":  "2026-03-01T14:30:00Z",
		"bad":       20260228.0
	}')
	assert got == {
		'ends_at': ['The ends at field must be a date after or equal to starts on.']
		'bad':     ['The bad field must be a date before starts on.']
	}
}

struct FixedInput {
	after_date           civil.Date
	after_or_equal_date  civil.Date
	before_date          civil.Date
	before_or_equal_date civil.Date
	equal_date           civil.Date
	after_time           time.Time
	before_time          time.Time
	equal_time           time.Time
	mismatch             time.Time
}

fn test_date_comparison_rules_take_fixed_dates_and_times() {
	min_date := civil.Date{2026, 5, 1}
	max_date := civil.Date{2026, 5, 10}
	cutoff := time.new(time.Time{
		year:  2026
		month: 5
		day:   1
		hour:  9
	})
	s := FixedInput{}
	rules := validation.rules_for(&s, field(&s.after_date, after(min_date)), field(&s.after_or_equal_date,
		after_or_equal(min_date)), field(&s.before_date, before(max_date)), field(&s.before_or_equal_date,
		before_or_equal(max_date)), field(&s.equal_date, date_equals(min_date)), field(&s.after_time,
		after(cutoff)), field(&s.before_time, before(cutoff)), field(&s.equal_time, date_equals(cutoff)),
		field(&s.mismatch, after(min_date)))
	// Values at the boundaries pass.
	mut passing := FixedInput{}
	assert check_as(mut passing, rules, '{
		"after_date":           "2026-05-02",
		"after_or_equal_date":  "2026-05-01",
		"before_date":          "2026-05-09",
		"before_or_equal_date": "2026-05-10",
		"equal_date":           "2026-05-01",
		"after_time":           "2026-05-01T09:00:01Z",
		"before_time":          "2026-05-01T08:59:59Z",
		"equal_time":           "2026-05-01T04:00:00-05:00",
		"mismatch":             "2026-05-02T00:00:00Z"
	}') == {
		'mismatch': ['The mismatch field must be a date after 2026-05-01.']
	}
	// Values on the wrong side of each boundary fail.
	mut failing := FixedInput{}
	assert check_as(mut failing, rules, '{
		"after_date":           "2026-05-01",
		"after_or_equal_date":  "2026-04-30",
		"before_date":          "2026-05-10",
		"before_or_equal_date": "2026-05-11",
		"equal_date":           "2026-05-02",
		"after_time":           "2026-05-01T09:00:00Z",
		"before_time":          "2026-05-01T09:00:00Z",
		"equal_time":           "2026-05-01T10:00:00Z"
	}') == {
		'after_date':           ['The after date field must be a date after 2026-05-01.']
		'after_or_equal_date':  ['The after or equal date field must be a date after or equal to 2026-05-01.']
		'before_date':          ['The before date field must be a date before 2026-05-10.']
		'before_or_equal_date': ['The before or equal date field must be a date before or equal to 2026-05-10.']
		'equal_date':           ['The equal date field must be a date equal to 2026-05-01.']
		'after_time':           ['The after time field must be a date after 2026-05-01T09:00:00Z.']
		'before_time':          ['The before time field must be a date before 2026-05-01T09:00:00Z.']
		'equal_time':           ['The equal time field must be a date equal to 2026-05-01T09:00:00Z.']
	}
}

struct NumInput {
	exact    validation.Value
	range    validation.Value
	tenths   validation.Value
	pairs    validation.Value
	tiny     validation.Value
	floating validation.Value
}

fn test_decimal_and_multiple_of_read_the_number_exactly() {
	mut s := NumInput{}
	rules := validation.rules_for(&s, field(&s.exact, decimal(2)), field(&s.range, decimal_between(1,
		3)), field(&s.tenths, multiple_of(0.1)), field(&s.pairs, multiple_of(2)), field(&s.tiny,
		multiple_of(0.3)), field(&s.floating, multiple_of(0.3)))
	assert check_as(mut s, rules, '{
		"exact":    "12.5",
		"range":    "12.5000",
		"tenths":   "0.3",
		"pairs":    "9007199254740993.00",
		"tiny":     "1e-100",
		"floating": 0.9
	}') == {
		'exact': ['The exact field must have 2 decimal places.']
		'range': ['The range field must have 1-3 decimal places.']
		'pairs': ['The pairs field must be a multiple of 2.']
		'tiny':  ['The tiny field must be a multiple of 0.3.']
	}
}

struct Shipment {
	shipping Address
	billing  ?Address
	lines    []Line
	account  Account
	note     string
	country  string
	gifts    []&Line
	extra    &Shipment = unsafe { nil }
}

fn (s &Shipment) rules() validation.Rules {
	return validation.rules_for(s, field(&s.note, required), field(&s.shipping.street, max(5)))
}

struct Address {
	street      string
	country     string
	postal_code string
}

fn (a &Address) rules() validation.Rules {
	return validation.rules_for(a, field(&a.street, required, alpha), field(&a.postal_code,
		when(a.country == 'US', required)).label('ZIP code'))
}

struct Line {
	quantity int
	price    f64
	cost     f64
}

fn (l &Line) rules() validation.Rules {
	return validation.rules_for(l, field(&l.quantity, between(1, 99).message('Order from :min to :max.')),
		field(&l.price, gt(&l.cost)))
}

struct Account {
	password     string
	confirmation string @[json: 'password_confirmation']
}

fn (a &Account) rules() validation.Rules {
	return validation.rules_for(a, field(&a.password, confirmed.message("The passwords don't match.")))
}

fn test_nested_structs_check_their_fields_with_their_own_rules() {
	first := Shipment{
		country:  'US'
		shipping: Address{
			country: 'CA'
			street:  'Long Street'
		}
		lines:    [Line{
			quantity: 0
			price:    5
			cost:     8
		}, Line{
			quantity: 2
			price:    9
			cost:     3
		}]
		account:  Account{
			password:     'secret'
			confirmation: 'secret'
		}
		gifts:    [unsafe { &Line(nil) }, &Line{
			quantity: 100
		}]
	}
	assert check_target(&first, '{
		"country":  "US",
		"shipping": {"country": "CA", "street": "Long Street"},
		"lines": [
			{"quantity": 0.0, "price": 5.0, "cost": 8.0},
			{"quantity": 2.0, "price": 9.0, "cost": 3.0}
		],
		"account": {"password": "secret", "password_confirmation": "secret"},
		"gifts":   [null, {"quantity": 100.0}]
	}') == {
		'shipping.street':  ['The shipping.street field must not be greater than 5 characters.',
			'The shipping.street field must only contain letters.']
		'lines.0.quantity': ['Order from 1 to 99.']
		'lines.0.price':    ['The lines.0.price field must be greater than 8.']
		'note':             ['The note field is required.']
		'gifts.1.quantity': ['Order from 1 to 99.']
	}

	second := Shipment{
		note:     'Leave at the door.'
		shipping: Address{
			country: 'US'
		}
		billing:  Address{
			street:  'Main'
			country: 'US'
		}
		account:  Account{
			password: 'secret'
		}
	}
	assert check_target(&second, '{
		"note":     "Leave at the door.",
		"shipping": {"country": "US"},
		"billing":  {"street": "Main", "country": "US"},
		"account":  {"password": "secret"}
	}') == {
		'shipping.street':      ['The shipping.street field is required.']
		'shipping.postal_code': ['The ZIP code field is required.']
		'billing.postal_code':  ['The ZIP code field is required.']
		'account.password':     ["The passwords don't match."]
	}
}

struct Invoice {
	currency string
	lines    []InvoiceLine
}

fn (i &Invoice) rules() validation.Rules {
	return validation.rules_for(i, field(&i.currency, required))
}

struct InvoiceLine {
	currency string
}

fn (l &InvoiceLine) rules() validation.Rules {
	return validation.rules_for(l, field(&l.currency, func(fn (ctx context.Context, f validation.Field) ! {
		currency, _ := validation.value_at(f.input(), 'currency')
		if currency.text() != f.str() {
			return f.fail('The :attribute must be ' + currency.text() + '.')
		}
	})))
}

fn test_a_nested_structs_rule_may_read_the_whole_input() {
	target := Invoice{
		currency: 'USD'
		lines:    [InvoiceLine{'USD'}, InvoiceLine{'EUR'}]
	}
	assert check_target(&target, '{
		"currency": "USD",
		"lines": [{"currency": "USD"}, {"currency": "EUR"}]
	}') == {
		'lines.1.currency': ['The lines.1.currency must be USD.']
	}
}

struct Menu {
	items []MenuItem
}

fn (m &Menu) rules() validation.Rules {
	return validation.rules_for(m, field(&m.items, required))
}

struct MenuItem {
	title    string
	children []MenuItem
}

fn (m &MenuItem) rules() validation.Rules {
	return validation.rules_for(m, field(&m.title, required))
}

fn test_a_nested_structs_rules_apply_at_every_depth_of_a_tree() {
	mut m := Menu{}
	assert check_as(mut m, validation.Rules{}, '{"items": [
		{"title": "Docs", "children": [{"children": [{}]}]}
	]}') == {
		'items.0.children.0.title':            ['The items.0.children.0.title field is required.']
		'items.0.children.0.children.0.title': ['The items.0.children.0.children.0.title field is required.']
	}
}

struct Playlist {
	tracks []Track
}

fn (p &Playlist) rules() validation.Rules {
	return validation.rules_for(p, field(&p.tracks, required))
}

struct Track {
	artists []string
}

fn (t &Track) rules() validation.Rules {
	return validation.rules_for(t, field(&t.artists, each(distinct)))
}

fn test_distinct_in_a_nested_structs_rules_compares_within_the_struct() {
	target := Playlist{
		tracks: [Track{
			artists: ['Taylor']
		}, Track{
			artists: ['Taylor', 'Jess', 'Jess']
		}]
	}
	assert check_target(&target, '{"tracks": [
		{"artists": ["Taylor"]},
		{"artists": ["Taylor", "Jess", "Jess"]}
	]}') == {
		'tracks.1.artists.1': ['The tracks.1.artists.1 field has a duplicate value.']
		'tracks.1.artists.2': ['The tracks.1.artists.2 field has a duplicate value.']
	}
}

struct StubFile {
	file_name string
	file_size i64
	mime      string
	ext       string
}

fn (f StubFile) name() string {
	return f.file_name
}

fn (f StubFile) size() i64 {
	return f.file_size
}

fn (f StubFile) content_type() string {
	return f.mime
}

fn (f StubFile) extension() string {
	return f.ext
}

fn (f StubFile) open() !io.Reader {
	return error('a stub file has nothing to read')
}

struct UploadForm {
	attachment validation.File
}

struct MimesCase {
	name  string
	types []string
	file  validation.File
	want  map[string][]string
}

fn test_mimes_takes_extensions_and_mime_types() {
	pdf := StubFile{'resume.pdf', 1024, 'application/pdf', 'pdf'}
	jpg := StubFile{'photo.jpg', 1024, 'image/jpeg', 'jpg'}
	mp4 := StubFile{'clip.mp4', 1024, 'video/mp4', 'mp4'}
	png := StubFile{'logo.png', 1024, 'image/png', 'png'}
	unknown := StubFile{'blob', 1024, '', ''}
	cases := [
		MimesCase{'matches extension in a mixed list', ['pdf', 'video/*'], pdf, {}},
		MimesCase{'matches wildcard family in a mixed list', ['pdf', 'video/*'], mp4, {}},
		MimesCase{'matches exact MIME type case-insensitively', ['APPLICATION/PDF'], pdf, {}},
		MimesCase{'matches wildcard family case-insensitively', ['VIDEO/*'], mp4, {}},
		MimesCase{'normalizes jpeg and leading dot', ['.JPEG'], jpg, {}},
		MimesCase{'rejects non-matching file with mimes message', ['pdf', 'video/*'], png, {
			'attachment': ['The attachment field must be a file of type: pdf, video/*.']
		}},
		MimesCase{'rejects unknown file even when list has empty or bare wildcard entries', [
			'',
			'.',
			'/*',
		], unknown, {
			'attachment': ['The attachment field must be a file of type: , ., /*.']
		}},
	]
	for c in cases {
		f := UploadForm{}
		failed := must_validate(validation.rules_for(&f, field(&f.attachment, mimes(...c.types))),
			validation.Input{
			target: validation.target(&f)
			files:  {
				'/attachment': [c.file]
			}
		})
		assert failed.to_map() == c.want, c.name
	}
}

struct MapMember {
	role                  string
	invite_code           string
	password              string
	password_confirmation string
	nickname              validation.Sometimes[string]
}

fn (m &MapMember) rules() validation.Rules {
	return validation.rules_for(m, field(&m.role, required, one_of('member', 'admin').message('Pick member or admin.')),
		field(&m.invite_code, when(m.role == 'admin', required)).label('invite code'),
		field(&m.password, confirmed), field(&m.nickname, min(3)))
}

struct MapMembersForm {
	users map[string]&MapMember
}

struct MapTracksForm {
	tracks map[string]Track
}

fn test_map_keys_with_dots_asterisks_and_empty_strings() {
	target := MapMembersForm{
		users: {
			'a':   &MapMember{
				role: 'member'
			}
			'a.b': &MapMember{
				role:                  'admin'
				password:              'secret123'
				password_confirmation: 'different'
				nickname:              validation.Sometimes[string]{
					value:   'ab'
					present: true
				}
			}
			'c.d': &MapMember{
				role: 'superadmin'
			}
			'':    &MapMember{
				role: 'admin'
			}
		}
	}
	assert check_target(&target, '{"users": {
		"a":   {"role": "member", "invite_code": ""},
		"a.b": {"role": "admin", "invite_code": "", "password": "secret123", "password_confirmation": "different", "nickname": "ab"},
		"c.d": {"role": "superadmin"},
		"":    {"role": "admin", "invite_code": ""}
	}}') == {
		'users..invite_code':    ['The invite code field is required.']
		'users.a.b.invite_code': ['The invite code field is required.']
		'users.a.b.password':    ['The users.a.b.password field confirmation does not match.']
		'users.a.b.nickname':    ['The users.a.b.nickname field must be at least 3 characters.']
		'users.c.d.role':        ['Pick member or admin.']
	}

	tracks := MapTracksForm{
		tracks: {
			'a.b':   Track{
				artists: ['Taylor', 'Taylor']
			}
			'*':     Track{
				artists: ['Jess']
			}
			'other': Track{
				artists: ['Jess']
			}
		}
	}
	assert check_target(&tracks, '{"tracks": {
		"a.b":   {"artists": ["Taylor", "Taylor"]},
		"*":     {"artists": ["Jess"]},
		"other": {"artists": ["Jess"]}
	}}') == {
		'tracks.a.b.artists.0': ['The tracks.a.b.artists.0 field has a duplicate value.']
		'tracks.a.b.artists.1': ['The tracks.a.b.artists.1 field has a duplicate value.']
	}
}

struct Bulk {
	tags []int
}

fn test_a_large_failing_wildcard_list_orders_and_formats_in_linear_time() {
	count := 5000
	b := Bulk{
		tags: []int{len: count}
	}
	// V's empty list reads as missing; a list of zeros is there.
	failed := must_validate(validation.rules_for(&b, field(&b.tags, each(min(1).message(':Attribute must be at least :min.')).label('tag #:position'))),
		validation.Input{
		target: validation.target(&b)
	})
	assert failed.len == count
	assert failed[0].field == 'tags.0' && failed[0].messages[0] == 'Tag #1 must be at least 1.'
	assert failed[count - 1].field == 'tags.4999'
		&& failed[count - 1].messages[0] == 'Tag #5000 must be at least 1.'
}

struct ScheduleForm {
	at        time.Time
	other_at  time.Time
	same_at   time.Time
	slots     []time.Time
	day       civil.Date
	other_day civil.Date
	days      []civil.Date
	any_at    validation.Value
	any_other validation.Value
	any_slots []validation.Value
	any_day   validation.Value
	any_days  []validation.Value
}

struct CsvRow {
	name      string
	email     string
	age       int
	active    bool
	note      ?string
	tags      []string
	empty     []string
	at        time.Time
	day       civil.Date
	opt_skip  validation.Sometimes[string]
	opt_blank validation.Sometimes[string]
	opt_val   validation.Sometimes[string]
	forbidden string
	blocked   string
}

fn test_direct_struct_time_date_and_presence_validation() {
	utc := time.new(time.Time{
		year:   2026
		month:  1
		day:    2
		hour:   3
		minute: 4
		second: 5
	})
	// 05:04:05 at UTC+2 is the same instant as 03:04:05 UTC; V's times
	// hold their instant.
	plus2 := utc
	later := time.new(time.Time{
		year:  2026
		month: 1
		day:   2
		hour:  4
	})
	day1 := civil.Date{2026, 1, 2}
	day2 := civil.Date{2026, 1, 3}
	f := ScheduleForm{}
	rules := validation.rules_for(&f, field(&f.at, not_one_of('2026-01-02T03:04:05Z'), different(&f.other_at)),
		field(&f.same_at, same(&f.other_at)), field(&f.slots, each(distinct)), field(&f.day,
		not_one_of('2026-01-02'), different(&f.other_day)), field(&f.days, each(distinct)),
		field(&f.any_at, not_one_of('2026-01-02T03:04:05Z'), different(&f.any_other)), field(&f.any_slots,
		each(distinct)), field(&f.any_day, not_one_of('2026-01-02')), field(&f.any_days, each(distinct)))
	// Equal times and dates fail not_one_of, different and distinct, and
	// pass same.
	matching := ScheduleForm{
		at:        plus2
		other_at:  utc
		same_at:   plus2
		slots:     [utc, plus2]
		day:       day1
		other_day: day1
		days:      [day1, day1]
		any_at:    plus2
		any_other: utc
		any_slots: [validation.Value(utc), plus2]
		any_day:   day1
		any_days:  [validation.Value(day1), day1]
	}
	mut errs := must_validate(rules, validation.Input{
		target: validation.target(&matching)
	})
	for name in ['at', 'slots.0', 'slots.1', 'day', 'days.0', 'days.1', 'any_at', 'any_slots.0',
		'any_slots.1', 'any_day', 'any_days.0', 'any_days.1'] {
		assert errs.messages(name).len > 0, name
	}
	assert errs.messages('at').len >= 2 && errs.messages('day').len >= 2
		&& errs.messages('any_at').len >= 2
	assert errs.messages('same_at').len == 0

	// Different times and dates pass.
	distinct_form := ScheduleForm{
		at:        later
		other_at:  utc
		same_at:   plus2
		slots:     [utc, later]
		day:       day2
		other_day: day1
		days:      [day1, day2]
		any_at:    later
		any_other: utc
		any_slots: [validation.Value(utc), later]
		any_day:   day2
		any_days:  [validation.Value(day1), day2]
	}
	assert must_validate(rules, validation.Input{
		target: validation.target(&distinct_form)
	}).len == 0

	// Validating a struct alone: presence, blank text, zero times and
	// dates, empty lists and Sometimes.
	row := CsvRow{
		name:      '   '
		email:     'not-an-email'
		opt_blank: validation.Sometimes[string]{
			present: true
		}
		opt_val:   validation.Sometimes[string]{
			value:   'ab'
			present: true
		}
		blocked:   'present'
	}
	row_rules := validation.rules_for(&row, field(&row.name, required, min(3)), field(&row.email,
		required, email), field(&row.age, required, present, filled, min(1)), field(&row.active,
		required, declined), field_named('note', required, email), field(&row.tags, required,
		min(1)), field(&row.empty, required, min(1)), field(&row.at, required, date_time),
		field(&row.day, required, date), field(&row.opt_skip, required, min(5)), field(&row.opt_blank,
		required), field(&row.opt_val, required, min(5)), field(&row.forbidden, prohibited),
		field(&row.blocked, prohibited))
	errs = must_validate(row_rules, validation.Input{
		target: validation.target(&row)
	})
	assert errs.to_map() == {
		'name':      ['The name field is required.']
		'email':     ['The email field must be a valid email address.']
		'age':       ['The age field must be at least 1.']
		'note':      ['The note field is required.']
		'tags':      ['The tags field is required.']
		'empty':     ['The empty field is required.']
		'at':        ['The at field is required.']
		'day':       ['The day field is required.']
		'opt_blank': ['The opt blank field is required.']
		'opt_val':   ['The opt val field must be at least 5 characters.']
		'blocked':   ['The blocked field is prohibited.']
	}

	// A zero time or date and an empty list skip other rules. V has no
	// nil list, so an empty one reads as missing too, where Go fails a
	// non-nil empty slice with min(1).
	opt_row := CsvRow{}
	errs = must_validate(validation.rules_for(&opt_row, field(&opt_row.tags, min(1)), field(&opt_row.empty,
		min(1)), field(&opt_row.at, date_time), field(&opt_row.day, date)), validation.Input{
		target: validation.target(&opt_row)
	})
	assert errs.len == 0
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
