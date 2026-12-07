module web

import sync
import json2
import laravel.validation

// Typed request input, ported from the Go port's web/validate.go: bind
// the body or the query string into a struct and check it against its
// rules.

// Authorizer is a form that decides whether the request may send it.
// validate and query call authorize before binding, and return its error.
pub interface Authorizer {
	authorize(mut r Request) !
}

// RequestRuled is a form whose rules depend on the request, such as the
// signed-in user. It is called after binding, in place of rules.
pub interface RequestRuled {
	request_rules(mut r Request) !validation.Rules
}

// bind decodes the body (JSON, a URL-encoded form or a multipart form's
// fields and uploads) into a new T. A value that doesn't fit its field is
// an InputError, a 422 naming the field. Missing fields keep their zero
// values.
// json decodes the body as JSON into a new T, such as a struct or a
// list, and leaves the body as it was. An empty body or one that isn't
// JSON is a 400, and one over the request's limits a 413.
pub fn (mut r Request) json[T]() !T {
	if r.body == '' {
		return bad_request('The request body is empty.', none)
	}
	r.check_body_limit(r.max.body)!
	mut numbers := map[string]string{}
	validation.decode_request_json(r.body, validation.JsonLimits{
		max_depth:     max_input_nesting
		max_key_bytes: max_json_key_bytes(r.max.body)
	}, mut numbers) or {
		if err is validation.JsonLimitError {
			if err.kind == 'depth' {
				return bad_request('The request body is nested more than ${max_input_nesting} levels deep.',
					none)
			}
			return post_too_large("the JSON body's keys add up to more than their ${size_text(max_json_key_bytes(r.max.body))} limit (Limits.body)")
		}
		// Invalid JSON is the decoder's to report.
	}
	return json2.decode[T](r.body) or {
		return bad_request('The request body must be valid JSON.', err)
	}
}

pub fn (mut r Request) bind[T]() !T {
	mut dst := T{}
	r.bind_into(mut dst)!
	return dst
}

// bind_into decodes the body into dst.
pub fn (mut r Request) bind_into[T](mut dst T) ! {
	r.check[T](mut dst, false, []validation.FieldRules{})!
}

// validate binds the body into a new T, as bind does, and checks it
// against the struct's rules. A form that is an Authorizer is asked first;
// failures are an InputError: a 422 for JSON, as Laravel answers.
pub fn (mut r Request) validate[T]() !T {
	mut form := T{}
	r.validate_into(mut form)!
	return form
}

// validate_into binds and validates the body into dst. fields, when given,
// take the place of the struct's rules.
pub fn (mut r Request) validate_into[T](mut dst T, fields ...validation.FieldRules) ! {
	r.validate_in_into('', mut dst, ...fields)!
}

// validate_in works like validate, and puts the errors in the named bag,
// for pages with several forms.
pub fn (mut r Request) validate_in[T](bag string) !T {
	mut form := T{}
	r.validate_in_into(bag, mut form)!
	return form
}

// validate_in_into works like validate_into, with errors in the named bag.
pub fn (mut r Request) validate_in_into[T](bag string, mut dst T, fields ...validation.FieldRules) ! {
	$if T !is $struct {
		$compile_error('web: validate needs a struct')
	}
	r.bag = bag
	r.authorize[T](mut dst)!
	r.check[T](mut dst, true, fields)!
}

// authorize runs the form's authorize method, and those of the structs it
// embeds, each its own.
fn (mut r Request) authorize[T](mut dst T) ! {
	// The form's own method runs, then those of the structs it embeds:
	// two embedded authorize methods leave none promoted to the form, so
	// each is called on its own struct.
	$if T is Authorizer {
		if validation.declares_method[T]('authorize') {
			// Through the interface: with two embedded authorize methods
			// and none of its own, V still counts the form an Authorizer
			// but can't name the method on it.
			mut own := Authorizer(dst)
			own.authorize(mut r)!
		}
	}
	$for field in T.fields {
		$if field.is_embed {
			authorize_embedded(mut r, mut dst.$(field.name))!
		}
	}
}

fn authorize_embedded[E](mut r Request, mut embedded E) ! {
	$if E is $struct {
		r.authorize[E](mut embedded)!
	}
}

// check binds the body into dst and, when validate is true, runs its
// rules, and reports every problem as one InputError. Without validate,
// it checks only that the input fits dst.
fn (mut r Request) check[T](mut dst T, validate bool, fields []validation.FieldRules) ! {
	r.parse_input()!
	register_request_rules[T]()
	// bind also fills a map or a list, as Go's Bind[map[string]any] does;
	// validate takes only a struct.
	target := $if T is $struct {
		validation.target(dst)
	} $else {
		validation.Target{
			ptr:   voidptr(&dst)
			shape: validation.shape_of[T]()
		}
	}
	data, mixed := shaped(r.input.data, r.input.files)
	mut failed := &BindFailures{}
	mut b := Binder{
		files:       r.input.files
		mixed:       mixed
		number_text: r.input.number_text
		failed:      failed
	}
	b.decode(target.ptr, target.shape, validation.Value(data), '', false)
	mut files := map[string][]validation.File{}
	for path, uploads in r.input.files {
		mut list := []validation.File{}
		for u in uploads {
			list << validation.File(u)
		}
		files[path] = list
	}
	input := validation.Input{
		data:          r.input.data
		files:         files
		target:        target
		invalid:       failed.entries
		number_text:   r.input.number_text
		rule_resolver: validation.RuleResolver(RequestRuleResolver{
			r: unsafe { &r }
		})
		fields:        fields
	}
	errs := if validate {
		validation.Validator{}.validate(r, input)!
	} else {
		input.mismatches()
	}
	if errs.len == 0 {
		return
	}
	return InputError{
		fields: errs
		bag:    r.error_bag()
	}
}

// error_bag is the bag the request's input errors go in when they don't
// name one: the bag its last validate_in chose, or the form's _form field.
fn (mut r Request) error_bag() string {
	if r.bag != '' {
		return r.bag
	}
	form := r.data()['_form'] or { validation.null }
	if form is string {
		return form
	}
	return ''
}

// RequestRuleResolver runs the request_rules methods of forms.
struct RequestRuleResolver {
	r &Request
}

fn (rr RequestRuleResolver) supports_rules(shape &validation.Shape) bool {
	return shape.name in request_rules_registry()
}

fn (rr RequestRuleResolver) resolve_rules(ptr voidptr, shape &validation.Shape) !validation.Rules {
	run := request_rules_registry()[shape.name] or { return validation.Rules{} }
	mut r := unsafe { rr.r }
	return run(ptr, mut r)
}

// invalid returns a failed response with message as a validation error
// on field, as a failed validate does.
pub fn invalid(field string, message string) Response {
	return fail(InputError{
		fields: [validation.FieldError{
			field:    field
			messages: [message]
		}]
	})
}

// invalid_errors returns a failed response with fields as validation
// errors.
pub fn invalid_errors(fields validation.Errors) Response {
	return fail(InputError{
		fields: fields
	})
}

type RequestRulesFn = fn (ptr voidptr, mut r Request) !validation.Rules

@[heap]
struct RulesRegistry {
mut:
	mu  &sync.RwMutex = sync.new_rwmutex()
	fns map[string]RequestRulesFn
}

const request_rules = &RulesRegistry{}

fn request_rules_registry() map[string]RequestRulesFn {
	mut reg := unsafe { request_rules }
	reg.mu.rlock()
	defer {
		reg.mu.runlock()
	}
	return reg.fns.clone()
}

// register_request_rules records the request_rules methods of T and of
// the structs it holds, so validation can call them by shape.
fn register_request_rules[T]() {
	mut reg := unsafe { request_rules }
	mut found := map[string]RequestRulesFn{}
	mut seen := map[string]bool{}
	register_type[T](mut found, mut seen)
	reg.mu.lock()
	for name, run in found {
		reg.fns[name] = run
	}
	reg.mu.unlock()
}

fn register_type[F](mut found map[string]RequestRulesFn, mut seen map[string]bool) {
	name := typeof[F]().name
	if name in seen {
		return
	}
	seen[name] = true
	$if F is $interface {
		// An interface holds no form to bind.
	} $else $if F is $array_fixed {
		probe := F{}
		register_field(&probe[0], mut found, mut seen)
	} $else $if F is $array {
		register_elem(F{}, mut found, mut seen)
	} $else $if F is $map {
		register_map_elem(F{}, mut found, mut seen)
	} $else $if F is $option {
		empty := F(none)
		register_option(empty, mut found, mut seen)
	} $else $if F is $pointer {
		empty := F(unsafe { nil })
		register_pointer(empty, mut found, mut seen)
	} $else $if F is $struct {
		$if F is RequestRuled {
			if validation.declares_method[F]('request_rules') {
				found[name] = fn [F] (ptr voidptr, mut r Request) !validation.Rules {
					mut form := unsafe { &F(ptr) }
					return form.request_rules(mut r)
				}
			}
		}
		probe := unsafe { &F(nil) }
		$for field in F.fields {
			// V reads a function field through the nil probe rather than
			// taking its address, and a function holds no form anyway.
			$if field.typ !is $function {
				register_field(unsafe { &probe.$(field.name) }, mut found, mut seen)
			}
		}
	}
}

fn register_field[E](_ &E, mut found map[string]RequestRulesFn, mut seen map[string]bool) {
	register_type[E](mut found, mut seen)
}

fn register_elem[E](_ []E, mut found map[string]RequestRulesFn, mut seen map[string]bool) {
	register_type[E](mut found, mut seen)
}

fn register_map_elem[E](_ map[string]E, mut found map[string]RequestRulesFn, mut seen map[string]bool) {
	register_type[E](mut found, mut seen)
}

fn register_option[E](_ ?E, mut found map[string]RequestRulesFn, mut seen map[string]bool) {
	register_type[E](mut found, mut seen)
}

fn register_pointer[E](_ &E, mut found map[string]RequestRulesFn, mut seen map[string]bool) {
	register_type[E](mut found, mut seen)
}

// query binds and validates the query string into a new T, ignoring the
// body. A field the query leaves out, sends blank or sends invalid keeps
// its zero value, so a stale bookmark such as ?page=abc doesn't fail the
// request; a failure on a required field is a 400 that lists the errors.
pub fn (mut r Request) query[T]() !T {
	mut params := T{}
	r.query_into(mut params)!
	return params
}

// query_into binds and validates the query string into dst, whose values
// are the defaults for parameters that are missing, blank, or invalid on
// an optional field. fields, when given, take the place of its rules.
pub fn (mut r Request) query_into[T](mut dst T, fields ...validation.FieldRules) ! {
	$if T !is $struct {
		$compile_error('web: query needs a struct')
	}
	r.authorize[T](mut dst)!
	query := r.query_data()!
	register_request_rules[T]()
	target := validation.target(dst)
	named := target.shape.named
	defaults := snapshot_fields(target.ptr, named)
	mut bind_failures := &BindFailures{}
	mut b := Binder{
		failed:            bind_failures
		preserve_defaults: true
	}
	b.decode(target.ptr, target.shape, validation.Value(query), '', false)
	failed, tracker := r.validate_query(target, query, bind_failures.entries, fields)!
	if failed.len == 0 {
		return
	}
	// Drop failing top-level parameters, restore their defaults, and
	// validate again until what is left passes or nothing more drops, so
	// rules that read other fields see the final values.
	mut first_seen := map[string][]validation.FieldError{}
	mut binding_failed := failing_top_pointers(bind_failures.entries, named)
	mut stripped := query.clone()
	mut dropped := map[string]bool{}
	mut current := failed
	mut current_tracker := tracker
	for {
		mut newly_dropped := false
		mut candidates := []string{}
		for name, _ in failing_top_fields(current, named) {
			if name in stripped {
				candidates << name
			}
		}
		candidates.sort()
		for name in select_query_drops(candidates, binding_failed, current_tracker.deps,
			current_tracker.implicit, named) {
			record_first_errors_for(mut first_seen, current, named, name)
			stripped.delete(name)
			binding_failed.delete(name)
			dropped[name] = true
			newly_dropped = true
		}
		// A rule on an omitted field with a default that fails against a
		// sent sibling, through Field.other, drops that sibling.
		if !newly_dropped && current_tracker.conflicts.len > 0 {
			for fe in current {
				others := current_tracker.conflicts[fe.field] or { continue }
				for other_path in others {
					top := top_field_name(other_path, named)
					if top in stripped {
						if top !in first_seen {
							first_seen[top] = [fe]
						}
						stripped.delete(top)
						binding_failed.delete(top)
						dropped[top] = true
						newly_dropped = true
					}
				}
			}
		}
		// A rule on a default that fails without such a culprit, such as
		// a rule.when another parameter set off, drops what is left.
		if !newly_dropped && current_tracker.conflicts.len > 0 && stripped.len > 0 {
			mut trigger := validation.FieldError{}
			mut has_default_err := false
			for fe in current {
				if fe.field in current_tracker.conflicts {
					trigger = fe
					has_default_err = true
					break
				}
			}
			if has_default_err {
				for name in stripped.keys() {
					if name !in first_seen {
						first_seen[name] = [trigger]
					}
					stripped.delete(name)
					binding_failed.delete(name)
					dropped[name] = true
					newly_dropped = true
				}
			}
		}
		if !newly_dropped {
			break
		}
		restore_fields(target.ptr, named, defaults, dropped)
		current, current_tracker = r.validate_query(target, stripped, map[string]validation.Failure{},
			fields)!
		if current.len == 0 {
			return
		}
	}
	mut strict := validation.Errors([]validation.FieldError{})
	mut seen_top := map[string]bool{}
	for fe in current {
		top := top_field_name(fe.field, named)
		if seen_top[top] {
			continue
		}
		seen_top[top] = true
		mut chosen := first_seen[top] or { []validation.FieldError{} }
		if chosen.len == 0 {
			chosen = [fe]
		}
		for item in chosen {
			for msg in item.messages {
				if msg !in strict.messages(item.field) {
					strict.add(item.field, msg)
				}
			}
		}
	}
	invalid := InputError{
		fields: strict
	}
	return HttpError{
		status:  400
		message: invalid.msg()
		cause:   invalid
	}
}

fn (mut r Request) validate_query(target validation.Target, data map[string]validation.Value, invalid map[string]validation.Failure, fields []validation.FieldRules) !(validation.Errors, &validation.QueryTracker) {
	mut tracker := &validation.QueryTracker{}
	failed := validation.Validator{}.validate(r, validation.Input{
		data:                 data
		target:               target
		invalid:              invalid
		defaults_from_target: true
		rule_resolver:        validation.RuleResolver(RequestRuleResolver{
			r: unsafe { &r }
		})
		fields:               fields
		tracker:              tracker
	})!
	return failed, tracker
}

fn record_first_errors_for(mut first_seen map[string][]validation.FieldError, failed validation.Errors, fields []validation.NamedField, target string) {
	if target in first_seen {
		return
	}
	mut list := []validation.FieldError{}
	for fe in failed {
		if top_field_name(fe.field, fields) == target {
			list << fe
		}
	}
	if list.len > 0 {
		first_seen[target] = list
	}
}

fn failing_top_pointers(invalid map[string]validation.Failure, fields []validation.NamedField) map[string]bool {
	mut names := map[string]bool{}
	for ptr, _ in invalid {
		path := validation.segments_of(ptr).join('.')
		top := top_field_name(path, fields)
		if top != '' {
			names[top] = true
		}
	}
	return names
}

fn select_query_drops(candidates []string, binding_failed map[string]bool, deps map[string][]string, implicit map[string]bool, fields []validation.NamedField) []string {
	if candidates.len <= 1 {
		return candidates
	}
	// Fields that failed to bind go first, so checks against them see
	// their defaults before valid siblings drop.
	mut bind_fails := []string{}
	for name in candidates {
		if binding_failed[name] {
			bind_fails << name
		}
	}
	if bind_fails.len > 0 && bind_fails.len < candidates.len {
		return bind_fails
	}
	// Then fields that fail on their own, before those whose failure came
	// from another failing candidate.
	mut in_candidates := map[string]bool{}
	for name in candidates {
		in_candidates[name] = true
	}
	mut dep_targets := map[string]bool{}
	for path, others in deps {
		top := top_field_name(path, fields)
		if !in_candidates[top] {
			continue
		}
		for other_path in others {
			other_top := top_field_name(other_path, fields)
			if other_top != top && in_candidates[other_top] {
				dep_targets[top] = true
				break
			}
		}
	}
	mut independent := []string{}
	for name in candidates {
		if !dep_targets[name] {
			independent << name
		}
	}
	if independent.len > 0 && independent.len < candidates.len {
		return independent
	}
	// Then optional fields, before required ones.
	mut required_top := map[string]bool{}
	for path, _ in implicit {
		required_top[top_field_name(path, fields)] = true
	}
	mut optional := []string{}
	for name in candidates {
		if !required_top[name] {
			optional << name
		}
	}
	if optional.len > 0 && optional.len < candidates.len {
		return optional
	}
	return candidates
}

fn snapshot_fields(ptr voidptr, fields []validation.NamedField) map[string][]u8 {
	mut saved := map[string][]u8{}
	for named in fields {
		mut bytes := []u8{len: named.shape.size}
		unsafe { vmemcpy(bytes.data, validation.at(ptr, named.offset), named.shape.size) }
		saved[named.name] = bytes
	}
	return saved
}

fn restore_fields(ptr voidptr, fields []validation.NamedField, defaults map[string][]u8, dropped map[string]bool) {
	for named in fields {
		if !dropped[named.name] {
			continue
		}
		field := validation.at(ptr, named.offset)
		if saved := defaults[named.name] {
			unsafe { vmemcpy(field, saved.data, named.shape.size) }
		} else {
			set_zero(field, named.shape)
		}
	}
}

fn failing_top_fields(failed validation.Errors, fields []validation.NamedField) map[string]bool {
	mut names := map[string]bool{}
	for fe in failed {
		top := top_field_name(fe.field, fields)
		if top != '' {
			names[top] = true
		}
	}
	return names
}

fn top_field_name(path string, fields []validation.NamedField) string {
	mut best := ''
	for named in fields {
		if (path == named.name || path.starts_with(named.name + '.')) && named.name.len > best.len {
			best = named.name
		}
	}
	if best != '' {
		return best
	}
	return path.all_before('.')
}
