// Module rule holds the built-in validation rules, which a form's rules
// method ties to its fields with validation.rules_for and field:
//
//	fn (f &StorePost) rules() validation.Rules {
//		return validation.rules_for(f,
//			rule.field(&f.title, rule.required, rule.max(100)),
//			rule.field(&f.status, rule.required, rule.one_of('draft', 'published')))
//	}
//
// Rules other than presence rules (such as required and present) skip a
// field that is missing, null or blank. Size rules such as min and max
// measure a field by its type: characters of text, the value of a number,
// the items of a list or map and the kilobytes of an upload. when makes
// rules conditional, each checks the items of a list or map, func makes a
// one-off rule, bail stops a field at its first failure, and unique and
// exists ask the database.
module rule

import context
import laravel.validation

// Check is a built-in rule whose message can be changed with message.
pub struct Check {
	name        string
	is_implicit bool
	text        string
	other_ptr   voidptr
	other_typ   int
	other_name  string
	other_path  string
	passes      fn (validation.Field) bool                  = unsafe { nil }
	passes_ctx  fn (context.Context, validation.Field) bool = unsafe { nil }
	passes_ref  fn (validation.Field, string) bool          = unsafe { nil }
	// replace returns the values of the message's placeholders.
	replace     fn (validation.Field) map[string]string         = unsafe { nil }
	replace_ref fn (validation.Field, string) map[string]string = unsafe { nil }
}

// message returns a copy of c that reports text in place of the rule's
// own message when it fails. Placeholders such as :attribute, :max and
// :position are still filled in.
pub fn (c Check) message(text string) Check {
	return Check{
		...c
		text: text
	}
}

// validate checks f against c and returns a Failure when it fails.
pub fn (c Check) validate(ctx context.Context, f validation.Field) ! {
	mut ok := false
	if !isnil(c.passes_ref) {
		if c.other_path == '' && !isnil(c.other_ptr) {
			panic('validation: rule.${c.name} must be used inside validation.rules_for')
		}
		ok = c.passes_ref(f, c.other_path)
	} else if !isnil(c.passes_ctx) {
		ok = c.passes_ctx(ctx, f)
	} else {
		ok = c.passes(f)
	}
	if ok {
		return
	}
	mut replace := map[string]string{}
	if !isnil(c.replace_ref) {
		replace = c.replace_ref(f, c.other_path)
	} else if !isnil(c.replace) {
		replace = c.replace(f)
	}
	return validation.Failure{
		rule:    c.name
		message: c.text
		replace: replace
	}
}

// implicit reports whether c runs on a field that is missing, null or
// blank too.
pub fn (c Check) implicit() bool {
	return c.is_implicit
}

// resolve_field resolves the field c compares with, inside rules_for.
pub fn (c Check) resolve_field(resolve fn (voidptr, int, string) string) validation.Rule {
	if isnil(c.other_ptr) {
		return c
	}
	return Check{
		...c
		other_path: resolve(c.other_ptr, c.other_typ, c.other_name)
		other_ptr:  unsafe { nil }
	}
}

// field ties rules to the field ptr points to, inside rules_for:
//
//	rule.field(&f.title, rule.required, rule.max(255))
pub fn field[T](ptr &T, rules ...validation.Rule) validation.FieldRules {
	return validation.field_rules(ptr, rules)
}

// field_named ties rules to the field input names path, for an option
// field, whose address V can't take:
//
//	rule.field_named('bio', rule.max(500))
pub fn field_named(path string, rules ...validation.Rule) validation.FieldRules {
	return validation.field_rules_named(path, rules)
}

// EachRule checks every item of a list, array or map field, inside field:
//
//	rule.field(&f.tags, rule.max(10), rule.each(rule.required, rule.max(50), rule.distinct))
pub struct EachRule {
	rules        []validation.Rule
	label_text   string
	invalid_text string
}

// each applies rules to every item of a list, array or map. Rules for the
// list itself go outside each, rules for its items inside.
pub fn each(rules ...validation.Rule) EachRule {
	return EachRule{
		rules: rules
	}
}

// label sets the name each item goes by in messages; it may use :index
// and :position for the item's index from 0 or its position from 1.
pub fn (e EachRule) label(label string) EachRule {
	return EachRule{
		...e
		label_text: label
	}
}

// invalid sets the message for an item that doesn't fit the items' type.
pub fn (e EachRule) invalid(message string) EachRule {
	return EachRule{
		...e
		invalid_text: message
	}
}

// each_spec returns the item rules, label and type-mismatch message.
pub fn (e EachRule) each_spec() ([]validation.Rule, string, string) {
	return e.rules, e.label_text, e.invalid_text
}

// validate panics: each works inside rules_for only.
pub fn (e EachRule) validate(ctx context.Context, f validation.Field) ! {
	panic('validation: rule.each must be used inside validation.rules_for')
}

// when applies rules only when cond is true, for conditions written in
// plain V:
//
//	rule.field(&s.address, rule.when(s.delivery == 'ship', rule.required))
pub fn when(cond bool, rules ...validation.Rule) validation.Rule {
	if !cond {
		return WhenGroup{}
	}
	return WhenGroup{
		rules: rules.clone()
	}
}

struct WhenGroup {
	rules []validation.Rule
}

fn (w WhenGroup) validate(ctx context.Context, f validation.Field) ! {
	panic('validation: rule.when must be used directly inside validation.rules_for')
}

fn (w WhenGroup) unwrap_rules() []validation.Rule {
	return w.rules
}

// message wraps any rule so it reports text in place of its own message.
// Built-in rules have a message method too.
pub fn message(r validation.Rule, text string) validation.Rule {
	if r is EachRule {
		mut wrapped := []validation.Rule{cap: r.rules.len}
		for item in r.rules {
			wrapped << message(item, text)
		}
		return EachRule{
			...r
			rules: wrapped
		}
	}
	if r is validation.RuleGroup {
		inner := r.unwrap_rules()
		mut wrapped := []validation.Rule{cap: inner.len}
		for item in inner {
			wrapped << message(item, text)
		}
		return WhenGroup{
			rules: wrapped
		}
	}
	return CustomMessage{
		inner: r
		text:  text
	}
}

struct CustomMessage {
	inner validation.Rule
	text  string
}

fn (m CustomMessage) validate(ctx context.Context, f validation.Field) ! {
	m.inner.validate(ctx, f) or {
		if err is validation.Failure {
			return validation.Failure{
				...err
				message: m.text
			}
		}
		if err is validation.Failures {
			if err.failures.len > 0 {
				return validation.Failure{
					...err.failures[0]
					message: m.text
				}
			}
		}
		return err
	}
}

fn (m CustomMessage) implicit() bool {
	inner := m.inner
	if inner is validation.ImplicitRule {
		return inner.implicit()
	}
	return false
}

fn (m CustomMessage) bail() bool {
	inner := m.inner
	if inner is validation.BailingRule {
		return inner.bail()
	}
	return false
}

fn (m CustomMessage) resolve_field(resolve fn (voidptr, int, string) string) validation.Rule {
	inner := m.inner
	if inner is validation.FieldResolver {
		return CustomMessage{
			inner: inner.resolve_field(resolve)
			text:  m.text
		}
	}
	return m
}

// fixed returns a replace function for placeholders that don't depend on
// the field.
fn fixed(values map[string]string) fn (validation.Field) map[string]string {
	return fn [values] (f validation.Field) map[string]string {
		return values.clone()
	}
}

fn other_label_ref(f validation.Field, other string) map[string]string {
	return {
		'other': f.other(other).label()
	}
}

// FuncRule is a rule made of a function, for a check that one form needs.
pub struct FuncRule {
	check fn (context.Context, validation.Field) ! = unsafe { nil }
}

// func makes a rule of a function:
//
//	rule.field(&f.username, rule.func(fn (ctx context.Context, field validation.Field) ! {
//		if field.str() == 'admin' {
//			return field.fail('The :attribute is reserved.')
//		}
//	}))
pub fn func(check fn (context.Context, validation.Field) !) FuncRule {
	return FuncRule{
		check: check
	}
}

// validate calls the function.
pub fn (r FuncRule) validate(ctx context.Context, field validation.Field) ! {
	r.check(ctx, field)!
}

// BailRule stops a field's rules at its first failure.
pub struct BailRule {}

// bail stops a field's rules at its first failure. Other fields still run
// theirs.
pub const bail = BailRule{}

// validate passes.
pub fn (b BailRule) validate(ctx context.Context, f validation.Field) ! {}

// bail reports that the rule stops its field at the first failure.
pub fn (b BailRule) bail() bool {
	return true
}

fn joined(values []string) string {
	return values.join(', ')
}

// other_ref returns the parts of a Check that compares with the field
// other points to.
fn other_ref[F](other &F) (voidptr, int, string) {
	if isnil(other) {
		panic('validation: a rule needs a pointer to another field, not nil')
	}
	return voidptr(other), typeof[F]().idx, typeof[F]().name
}
