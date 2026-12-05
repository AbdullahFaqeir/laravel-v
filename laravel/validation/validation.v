// Module validation checks request input against declarative rules before
// a handler uses it.
//
// A form is a struct with a rules method that ties rules to its fields
// with rules_for and rule.field:
//
//	struct StorePost {
//		title string
//		tags  []string
//	}
//
//	fn (f &StorePost) rules() validation.Rules {
//		return validation.rules_for(f,
//			rule.field(&f.title, rule.required, rule.max(255)),
//			rule.field(&f.tags, rule.each(rule.distinct)))
//	}
//
// The built-in rules live in the rule module. validate checks a struct
// outside a request; a Rule of your own checks anything else.
module validation

import context

// Rule checks one Field. validate returns nothing when the field passes, a
// Failure when it fails, and any other error when it can't check it (such
// as a failed query), which stops validation.
//
// Rules skip a field that is missing, null or blank, unless the rule is an
// ImplicitRule whose implicit method returns true. When an implicit rule
// fails, no further rule runs on the field.
pub interface Rule {
	validate(ctx context.Context, field Field) !
}

// ImplicitRule is a Rule that runs on missing, null and blank fields too.
pub interface ImplicitRule {
	implicit() bool
}

// BailingRule is a Rule that stops a field's rules at its first failure.
pub interface BailingRule {
	bail() bool
}

// Rules holds the rules, labels and type-mismatch messages of a struct's
// fields. rules_for builds them.
pub struct Rules {
mut:
	set     bool
	owner   int
	fields  map[string][]Rule
	labels  map[string]string
	invalid map[string]string
}

// is_set reports whether rules_for built the rules.
pub fn (rs Rules) is_set() bool {
	return rs.set
}

// paths returns the patterns the rules check, such as title or tags.*.
pub fn (rs Rules) paths() []string {
	mut keys := rs.fields.keys()
	keys.sort()
	return keys
}

// rules_at returns the rules for one pattern.
pub fn (rs Rules) rules_at(path string) []Rule {
	return rs.fields[path] or { []Rule{} }
}

// Failure reports that a Field did not pass a Rule.
pub struct Failure {
	Error
pub:
	// rule names the rule that failed, such as max; its default message
	// is found by it.
	rule string
	// message is a message of its own, with placeholders such as
	// :attribute. Left empty, the rule's default message is used.
	message string
	// replace fills in more placeholders, such as max: 255 for :max.
	replace map[string]string
}

// msg returns the message, or which rule failed.
pub fn (f Failure) msg() string {
	if f.message != '' {
		return f.message
	}
	return 'the ${f.rule} rule failed'
}

// Failures reports more than one Failure from one rule.
pub struct Failures {
	Error
pub:
	failures []Failure
}

// msg returns the messages of the failures.
pub fn (f Failures) msg() string {
	return f.failures.map(it.msg()).join('\n')
}

// Validation stops collecting errors after this many bytes of keys and
// messages, keeping at least the first error, so a long list of bad items
// can't swell a 422 response.
const max_error_bytes = 256 << 10

fn errors_full(count int, bytes int) bool {
	return count > 0 && bytes >= max_error_bytes
}

// FieldError holds the messages of one field that failed.
pub struct FieldError {
pub:
	field string
pub mut:
	messages []string
}

// Errors lists the fields that failed, in the order of the struct's
// fields. Its JSON is an object from each field's path to its messages.
pub type Errors = []FieldError

// messages returns the messages for the field at path; none when it has
// none.
pub fn (e Errors) messages(path string) []string {
	for field in e {
		if field.field == path {
			return field.messages
		}
	}
	return []string{}
}

// has reports whether the field at path failed.
pub fn (e Errors) has(path string) bool {
	for field in e {
		if field.field == path {
			return true
		}
	}
	return false
}

// add adds message to the field at path, adding the field at the end when
// it has no errors yet:
//
//	errs.add('items.0.quantity', 'Only 3 are left in stock.')
pub fn (mut e Errors) add(path string, message string) {
	for i in 0 .. e.len {
		if e[i].field == path {
			e[i].messages << message
			return
		}
	}
	e << FieldError{
		field:    path
		messages: [message]
	}
}

// to_map returns each field's messages by path.
pub fn (e Errors) to_map() map[string][]string {
	mut out := map[string][]string{}
	for field in e {
		out[field.field] = field.messages
	}
	return out
}

// to_json writes an object from each field's path to its messages, in
// order.
pub fn (e Errors) to_json() string {
	mut items := []string{}
	for field in e {
		items << to_json(field.field) + ':' + to_json(field.messages.map(Value(it)))
	}
	return '{' + items.join(',') + '}'
}

// Target is the struct that validation checks: a pointer to it and its
// type.
pub struct Target {
pub:
	ptr   voidptr
	shape &Shape = unsafe { nil }
}

// target returns the Target for a struct.
pub fn target[S](p &S) Target {
	$if S !is $struct {
		$compile_error('validation: a target must be a struct')
	}
	return Target{
		ptr:   voidptr(p)
		shape: shape_of[S]()
	}
}

// RuleResolver runs rules methods that take more than nothing, such as a
// form's request_rules method in web.
pub interface RuleResolver {
	// supports_rules reports whether resolve_rules can run the rules of
	// a struct of type shape.
	supports_rules(shape &Shape) bool
	// resolve_rules runs the rules of the struct at ptr.
	resolve_rules(ptr voidptr, shape &Shape) !Rules
}

// QueryTracker records, for web's query_into, which fields failed because
// of what other fields sent, and which presence rules ran.
@[heap]
pub struct QueryTracker {
pub mut:
	conflicts map[string][]string
	deps      map[string][]string
	implicit  map[string]bool
}

fn (mut t QueryTracker) record(field string, others []string) {
	mut existing := t.conflicts[field] or { []string{} }
	for other in others {
		if other !in existing {
			existing << other
		}
	}
	t.conflicts[field] = existing
}

fn (mut t QueryTracker) record_deps(field string, others []string) {
	if others.len == 0 {
		return
	}
	mut existing := t.deps[field] or { []string{} }
	for other in others {
		if other !in existing {
			existing << other
		}
	}
	t.deps[field] = existing
}

// Input holds the struct that validation checks and, optionally, the
// request data bound into it, its uploads, the values that failed to bind
// and the numbers as the request spelled them.
pub struct Input {
pub mut:
	// target is the struct, bound from data. Without data or files,
	// validation reads the struct's fields themselves. The rules of
	// nested structs run on each bound one, so they can look at its
	// values with rule.when.
	target Target
	// data is the request data that was bound into the target, the
	// query and body merged. Without it, presence and values are read
	// from the struct.
	data ?map[string]Value
	// files holds uploads by JSON pointer, such as /avatar or
	// /items/0/file.
	files map[string][]File
	// invalid holds the fields whose values didn't fit the struct, such
	// as words for an int field, by JSON pointer, with the Failure to
	// report. Rules skip them.
	invalid map[string]Failure
	// number_text holds numbers as the request spelled them, by JSON
	// pointer.
	number_text map[string]string
	// defaults_from_target, with data, checks a field that the input
	// leaves out against the value the struct already holds, as web's
	// query_into does, while presence rules such as required still look
	// at the input.
	defaults_from_target bool
	// rule_resolver runs rules methods of other signatures.
	rule_resolver ?RuleResolver
	// fields replaces the struct's own rules when it isn't empty.
	fields []FieldRules
	// tracker, when set, records for query_into.
	tracker &QueryTracker = unsafe { nil }
}

// validate checks a struct's fields, without a request, and returns the
// fields that failed in the order of the struct's fields. A rule that
// returns an error other than a Failure stops validation with it.
//
// Without fields, the struct's own rules method runs, if it has one. With
// fields, rules_for builds rules from them in its place. The rules of nested
// structs inside the target run too; a nested struct behind an empty
// pointer or option is skipped.
pub fn validate[S](ctx context.Context, target &S, fields ...FieldRules) !Errors {
	t := target_of(target)
	mut v := Validator{}
	if fields.len > 0 {
		v = Validator{
			rules: for_target(t, ...fields)
		}
	}
	return v.validate(ctx, Input{
		target: t
	})
}

fn target_of[S](p &S) Target {
	if isnil(p) {
		panic('validation: validate needs a struct, not nil')
	}
	return target(p)
}

// Validator checks an Input against rules. Without rules, the target's
// own rules method runs.
pub struct Validator {
pub:
	rules Rules
}

struct Planned {
	found    Match
	group    RuleGroupEntry
	place    Place
	left_out bool
}

// validate checks an input against the validator's rules and returns the
// fields that failed, in the order of the struct's fields.
pub fn (v Validator) validate(ctx context.Context, input Input) !Errors {
	if !input.target.is_valid() {
		panic('validation: Input.target must be a struct')
	}
	mut rules := v.rules
	if !rules.set && input.fields.len > 0 {
		rules = for_target(input.target, ...input.fields)
	}
	mut run := prepare(rules, input)!
	mut failed, mut failed_bytes := run.mismatches(input)
	if errors_full(failed.len, failed_bytes) {
		return run.ordered(failed)
	}
	// Matches are grouped by pointer, so the rules of two declarations of
	// one field share bail.
	mut by_pointer := map[string][]Planned{}
	mut order := []string{}
	for g in run.groups {
		for found in run.expand(g.base, g.pattern) {
			if has_invalid_ancestor(input.invalid, found.pointer) {
				continue
			}
			if failure := input.invalid[found.pointer] {
				if failure.rule != 'required' {
					continue
				}
			}
			place, _ := walk_segments(run.root, found.segments)
			mut left_out := found.left_out
				|| (run.has_data && run.left_out(found.segments, place.sometimes))
			if g.optional.len > 0 && run.has_data && run.absent(found.segments, g.optional) {
				left_out = true
			}
			if left_out && !run.has_default_at(found.segments) {
				continue
			}
			if found.pointer !in by_pointer {
				order << found.pointer
			}
			mut planned := by_pointer[found.pointer] or { []Planned{} }
			planned << Planned{
				found:    found
				group:    g
				place:    place
				left_out: left_out
			}
			by_pointer[found.pointer] = planned
		}
	}
	for ptr in order {
		if errors_full(failed.len, failed_bytes) {
			break
		}
		entries := by_pointer[ptr] or { []Planned{} }
		mut bail := false
		for p in entries {
			for rule in p.group.rules {
				if is_bail(rule) {
					bail = true
				}
			}
		}
		mut messages := []string{}
		for p in entries {
			stars := if p.found.stars.len == 0 { p.place.stars } else { p.found.stars }
			field := Field{
				path:        p.found.path
				value:       p.found.value
				present:     p.found.present
				segments:    p.found.segments
				pointer:     p.found.pointer
				rel_pattern: p.group.pattern
				stars:       stars
				base:        p.found.base
				ftype:       p.place.typ
				transform:   p.place.transform
				run:         run
			}
			got, stopped := run.check_one(ctx, field, p.group.rules, bail, p.left_out)!
			messages << got
			if stopped {
				break
			}
		}
		if messages.len > 0 {
			had := ptr in failed
			existing := failed[ptr] or { []string{} }
			if !had {
				failed_bytes += ptr.len
			}
			mut replaced := false
			if failure := input.invalid[ptr] {
				if failure.rule == 'required' {
					for msg in existing {
						failed_bytes -= msg.len
					}
					failed[ptr] = messages
					replaced = true
				}
			}
			if !replaced {
				mut all := existing.clone()
				all << messages
				failed[ptr] = all
			}
			for msg in messages {
				failed_bytes += msg.len
			}
		}
	}
	return run.ordered(failed)
}

fn (t Target) is_valid() bool {
	return !isnil(t.ptr) && !isnil(t.shape) && t.shape.kind == .structure
}

// prepare returns a run over the input with the given rules, or the
// target's own, and the rules of every embedded and nested struct.
fn prepare(rules Rules, input Input) !&Run {
	mut run := new_run(input)
	mut own := rules
	root := input.target.shape
	mut seen := map[int]bool{}
	run.check_schema(root, false, false, mut seen)
	if !own.set {
		rs, ok := run.rules_of(input.target.ptr, root)!
		if ok {
			own = rs
		}
	}
	if own.set {
		run.add_rules([]string{}, []int{}, own, none)
	}
	mut visiting := map[voidptr]bool{}
	run.gather_value(run.target, []string{}, []int{}, mut visiting)!
	return run
}

// mismatches returns Errors for every value that failed to bind, in the
// order of the struct's fields, without running any rule.
pub fn (input Input) mismatches() Errors {
	mut run := new_run(input)
	failed, _ := run.mismatches(input)
	return run.ordered(failed)
}

fn new_run(input Input) &Run {
	mut target := Ref{}
	mut root := &Shape(unsafe { nil })
	if input.target.is_valid() {
		target = Ref{
			ptr:   input.target.ptr
			shape: input.target.shape
		}
		root = input.target.shape
	}
	has_data := input.data != none || input.files.len > 0
	return &Run{
		data:                 with_files(input, root)
		has_data:             has_data
		defaults_from_target: has_data && input.defaults_from_target
		root:                 root
		target:               target
		resolver:             input.rule_resolver
		numbers:              input.number_text
		invalid_inputs:       input.invalid
		tracker:              input.tracker
	}
}

// mismatches returns the message of each value that failed to bind, by
// pointer, with the size of the keys and messages.
fn (mut r Run) mismatches(input Input) (map[string][]string, int) {
	mut failed := map[string][]string{}
	mut bytes := 0
	for ptr, failure in input.invalid {
		field := r.field(ptr)
		mut f := failure
		if failure.rule != 'required' {
			if text := r.invalid_message(field.path_segments()) {
				f = Failure{
					...failure
					message: text
				}
			}
		}
		msg := r.message(field, f)
		failed[ptr] = [msg]
		bytes += field.path.len + msg.len
	}
	return failed, bytes
}

struct OmittedCheck {
mut:
	active    bool
	called    bool
	any_found bool
	submitted []string
}

// Run is one call to validate.
@[heap]
struct Run {
mut:
	groups               []RuleGroupEntry
	labels               []ScopedText
	invalid_msgs         []ScopedText
	data                 Value = null
	has_data             bool
	defaults_from_target bool
	root                 &Shape = unsafe { nil }
	target               Ref
	resolver             ?RuleResolver
	counts               map[string]&RepeatCounts
	numbers              map[string]string
	invalid_inputs       map[string]Failure
	omitted_check        OmittedCheck
	tracking_reads       bool
	other_reads          []string
	tracker              &QueryTracker = unsafe { nil }
}

fn has_invalid_ancestor(invalid map[string]Failure, ptr string) bool {
	if invalid.len == 0 {
		return false
	}
	mut p := parent_pointer(ptr)
	for p != '' {
		if p in invalid {
			return true
		}
		p = parent_pointer(p)
	}
	return false
}

fn (r &Run) has_default_at(segments []string) bool {
	if !r.defaults_from_target {
		return false
	}
	r.target_default_at(segments) or { return false }
	return true
}

// field returns the field at ptr in the input.
fn (mut r Run) field(ptr string) Field {
	segments := segments_of(ptr)
	place, _ := walk_segments(r.root, segments)
	value, present := lookup_segments(r.data, segments)
	path := segments.join('.')
	return Field{
		path:        path
		value:       value
		present:     present
		segments:    segments
		pointer:     ptr
		rel_pattern: path
		stars:       place.stars
		ftype:       place.typ
		run:         r
	}
}

// left_out reports whether the input leaves out a Sometimes that holds the
// field at segments, sometimes being how many steps lead to each.
fn (r &Run) left_out(segments []string, sometimes []int) bool {
	for depth in sometimes {
		_, present := lookup_segments(r.data, segments[..depth])
		if !present {
			return true
		}
	}
	return false
}

// absent reports whether the input leaves out, or sends null for, a
// pointer, list or map that holds the field at segments.
fn (r &Run) absent(segments []string, optional []int) bool {
	for depth in optional {
		value, _ := lookup_segments(r.data, segments[..depth])
		if value is Null {
			return true
		}
	}
	return false
}

fn (mut r Run) check_one(ctx context.Context, field Field, rules []Rule, bail bool, left_out bool) !([]string, bool) {
	mut messages := []string{}
	mut def_val := null
	mut has_default := false
	if is_blank(field.value) && r.defaults_from_target {
		if field.pointer !in r.invalid_inputs {
			if found := r.target_default_at(field.segments) {
				def_val = found
				has_default = true
			}
		}
	}
	for rule in rules {
		if is_bail(rule) {
			continue
		}
		implicit := is_implicit(rule)
		if implicit {
			if left_out {
				continue
			}
			if !isnil(r.tracker) {
				mut tracker := r.tracker
				tracker.implicit[field.path] = true
			}
		} else if is_blank(field.value) {
			if !has_default {
				continue
			}
			default_field := Field{
				...field
				value:   def_val
				present: true
			}
			r.omitted_check = OmittedCheck{
				active: true
			}
			rule.validate(ctx, default_field) or {
				check := r.omitted_check
				r.omitted_check = OmittedCheck{}
				failures := extract_failures(err) or {
					return error('validation: ${field.path}: ${err.msg()}')
				}
				if check.called && !check.any_found {
					continue
				}
				for failure in failures {
					messages << r.message(default_field, failure)
				}
				if !isnil(r.tracker) {
					mut tracker := r.tracker
					tracker.record(field.path, check.submitted)
				}
				if bail {
					return messages, true
				}
				continue
			}
			r.omitted_check = OmittedCheck{}
			continue
		}
		r.tracking_reads = !isnil(r.tracker)
		r.other_reads = []string{}
		rule.validate(ctx, field) or {
			r.tracking_reads = false
			failures := extract_failures(err) or {
				return error('validation: ${field.path}: ${err.msg()}')
			}
			if !isnil(r.tracker) {
				mut tracker := r.tracker
				tracker.record_deps(field.path, r.other_reads)
			}
			for failure in failures {
				messages << r.message(field, failure)
			}
			if bail || implicit {
				return messages, true
			}
			continue
		}
		r.tracking_reads = false
	}
	return messages, false
}

// extract_failures returns the Failures an error holds; none when it holds
// anything else.
pub fn extract_failures(err IError) ?[]Failure {
	if err is Failure {
		return [err]
	}
	if err is Failures {
		if err.failures.len == 0 {
			return none
		}
		return err.failures
	}
	return none
}

fn is_implicit(rule Rule) bool {
	if rule is ImplicitRule {
		return rule.implicit()
	}
	return false
}

fn is_bail(rule Rule) bool {
	if rule is BailingRule {
		return rule.bail()
	}
	return false
}

// with_files returns the input with each upload at its path, so rules see
// files as they see other values.
fn with_files(input Input, root &Shape) Value {
	data := (input.data or { map[string]Value{} }).clone()
	if input.files.len == 0 {
		return Value(data)
	}
	mut out := Value(data.clone())
	mut ptrs := input.files.keys()
	ptrs.sort()
	for ptr in ptrs {
		files := input.files[ptr] or { []File{} }
		if files.len == 0 {
			continue
		}
		segments := segments_of(ptr)
		place, _ := walk_segments(root, segments)
		mut value := Value(files[0])
		if files.len > 1 || kind_of_type(place.typ) == .list {
			value = Value(files.map(Value(it)))
		}
		out = set_at(out, segments, value)
	}
	return out
}

fn (r &Run) ordered(failed map[string][]string) Errors {
	mut keys := map[string][]Part{}
	for ptr, _ in failed {
		place, _ := walk_segments(r.root, segments_of(ptr))
		keys[ptr] = place.key
	}
	mut ptrs := failed.keys()
	ptrs.sort_with_compare(fn [keys] (a &string, b &string) int {
		c := compare_keys(keys[*a] or { []Part{} }, keys[*b] or { []Part{} })
		if c != 0 {
			return c
		}
		return compare_strings(*a, *b)
	})
	mut fields := Errors([]FieldError{})
	mut seen := map[string]int{}
	mut bytes := 0
	for ptr in ptrs {
		path := segments_of(ptr).join('.')
		mut idx := seen[path] or { -1 }
		mut exists := idx >= 0
		if !exists && errors_full(fields.len, bytes) {
			break
		}
		for message in failed[ptr] or { []string{} } {
			if !exists {
				idx = fields.len
				seen[path] = idx
				fields << FieldError{
					field:    path
					messages: [message]
				}
				bytes += path.len + message.len
				exists = true
				continue
			}
			// A field shows each message once, as in Laravel, even when
			// two rules or two keys give it the same one.
			if message !in fields[idx].messages {
				fields[idx].messages << message
				bytes += message.len
			}
		}
	}
	return fields
}
