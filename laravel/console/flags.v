module console

import os
import strconv
import time

// Argument describes a positional argument of a command, as its
// arguments method lists them.
pub struct Argument {
pub:
	// name is the argument's placeholder in help, such as ID.
	name string
	// description says what the argument is.
	description string
	// required fails the command line without the argument.
	required bool
	// many lets the last argument take one value or more, such as IDs.
	many bool
}

// FlagKind is the kind of value an option takes.
pub enum FlagKind {
	bool_kind
	string_kind
	int_kind
	float_kind
	duration_kind
	func_kind
}

// Flag is an option a command declares.
pub struct Flag {
pub:
	name          string
	kind          FlagKind
	default_value string
	usage         string
	// check takes the value of a func option, each time it's given, and
	// fails with what it should have been.
	check ?fn (string) !
}

// Flags are the options a command declares in its flags method, as the Go
// port's commands declare theirs on a flag.FlagSet. The console's
// flag_bool, flag_string, flag_int, flag_float and flag_duration read
// them, with their defaults when they aren't given:
//
//	fn (p PrunePosts) flags(mut f console.Flags) {
//		f.int_var('days', 30, 'Delete drafts last edited more than this many `days` ago')
//	}
//
// A usage's word in backticks names the option's value in help.
@[heap]
pub struct Flags {
pub mut:
	list []Flag
}

// bool_var declares an option that is given or not, such as --force.
pub fn (mut f Flags) bool_var(name string, default_value bool, usage string) {
	f.list << Flag{
		name:          name
		kind:          .bool_kind
		default_value: default_value.str()
		usage:         usage
	}
}

// string_var declares an option that takes text.
pub fn (mut f Flags) string_var(name string, default_value string, usage string) {
	f.list << Flag{
		name:          name
		kind:          .string_kind
		default_value: default_value
		usage:         usage
	}
}

// int_var declares an option that takes a whole number.
pub fn (mut f Flags) int_var(name string, default_value int, usage string) {
	f.list << Flag{
		name:          name
		kind:          .int_kind
		default_value: default_value.str()
		usage:         usage
	}
}

// float_var declares an option that takes a number.
pub fn (mut f Flags) float_var(name string, default_value f64, usage string) {
	f.list << Flag{
		name:          name
		kind:          .float_kind
		default_value: format_float(default_value)
		usage:         usage
	}
}

// duration_var declares an option that takes a duration, such as 90s or
// 5m, as Go's time.ParseDuration reads it.
pub fn (mut f Flags) duration_var(name string, default_value time.Duration, usage string) {
	f.list << Flag{
		name:          name
		kind:          .duration_kind
		default_value: duration_text(default_value)
		usage:         usage
	}
}

// func_var declares an option whose value check takes each time it's
// given, as Go's flags.Func does; option_values returns every value given.
pub fn (mut f Flags) func_var(name string, usage string, check fn (string) !) {
	f.list << Flag{
		name:  name
		kind:  .func_kind
		usage: usage
		check: check
	}
}

// lookup returns the option named name.
pub fn (f &Flags) lookup(name string) ?Flag {
	for flag in f.list {
		if flag.name == name {
			return flag
		}
	}
	return none
}

// sorted returns the options in name order, as Go's FlagSet.VisitAll
// visits them.
pub fn (f &Flags) sorted() []Flag {
	mut all := f.list.clone()
	all.sort(a.name < b.name)
	return all
}

// is_bool reports whether the option is given without a value.
pub fn (f Flag) is_bool() bool {
	return f.kind == .bool_kind
}

// set checks a value given for the option, and fails with what it should
// have been, as Go's flag package and the Go port's explain do.
pub fn (f Flag) set(value string) ! {
	match f.kind {
		.bool_kind {
			parse_bool(value) or { return error('expected true or false') }
		}
		.int_kind {
			parse_go_int(value) or { return error('expected a whole number') }
		}
		.float_kind {
			parse_go_float(value) or { return error('expected a number') }
		}
		.duration_kind {
			parse_duration(value) or { return error('expected a duration, such as 90s or 5m') }
		}
		.func_kind {
			if check := f.check {
				check(value)!
			}
		}
		.string_kind {}
	}
}

// unquote_usage returns the name of the option's value and its usage, as
// Go's flag.UnquoteUsage does: the first word in backticks, without them,
// or the name of its type.
pub fn (f Flag) unquote_usage() (string, string) {
	usage := f.usage
	if start := usage.index('`') {
		rest := usage[start + 1..]
		if end := rest.index('`') {
			name := rest[..end]
			return name, usage[..start] + name + rest[end + 1..]
		}
	}
	name := match f.kind {
		.bool_kind { '' }
		.string_kind { 'string' }
		.int_kind { 'int' }
		.float_kind { 'float' }
		.duration_kind { 'duration' }
		.func_kind { 'value' }
	}
	return name, usage
}

// parse_bool reads a boolean as Go's strconv.ParseBool does.
pub fn parse_bool(value string) ?bool {
	return match value {
		'1', 't', 'T', 'TRUE', 'true', 'True' { true }
		'0', 'f', 'F', 'FALSE', 'false', 'False' { false }
		else { none }
	}
}

// parse_go_int reads a whole number as Go's strconv.ParseInt(s, 0, 64)
// does: a sign, a 0x, 0o or 0b prefix or a leading 0 for octal, and
// underscores between digits with a prefix.
pub fn parse_go_int(value string) ?i64 {
	mut s := value
	mut negative := false
	if s.starts_with('+') || s.starts_with('-') {
		negative = s[0] == `-`
		s = s[1..]
	}
	if s == '' {
		return none
	}
	mut base := 10
	mut prefixed := false
	if s.len > 1 && s[0] == `0` {
		lower := s[1].ascii_str().to_lower()
		if lower == 'x' {
			base, s, prefixed = 16, s[2..], true
		} else if lower == 'o' {
			base, s, prefixed = 8, s[2..], true
		} else if lower == 'b' {
			base, s, prefixed = 2, s[2..], true
		} else {
			base, s, prefixed = 8, s[1..], true
		}
	}
	if s.contains('_') {
		// Underscores go only between digits, after a prefix.
		if !prefixed || s.starts_with('_') || s.ends_with('_') || s.contains('__') {
			return none
		}
		s = s.replace('_', '')
	}
	if s == '' {
		return none
	}
	n := strconv.parse_uint(s, base, 64) or { return none }
	if negative {
		if n > u64(9223372036854775808) {
			return none
		}
		return -i64(n)
	}
	if n > u64(9223372036854775807) {
		return none
	}
	return i64(n)
}

// parse_go_float reads a number as Go's strconv.ParseFloat does, for the
// forms a command line gives.
pub fn parse_go_float(value string) ?f64 {
	s := value.trim_space()
	if s == '' || s != value {
		return none
	}
	lower := s.to_lower().trim_left('+-')
	if lower in ['inf', 'infinity', 'nan'] {
		return strconv.atof64(s.to_lower().replace('infinity', 'inf')) or { return none }
	}
	for c in s {
		if !(c.is_digit() || c in [`.`, `e`, `E`, `+`, `-`, `_`]) {
			return none
		}
	}
	return strconv.atof64(s.replace('_', '')) or { return none }
}

fn format_float(v f64) string {
	if v == f64(i64(v)) && v < 1e21 && v > -1e21 {
		return i64(v).str()
	}
	return '${v}'
}

const duration_units = {
	'ns': i64(1)
	'us': i64(1000)
	'µs': i64(1000)
	'μs': i64(1000)
	'ms': i64(1000000)
	's':  i64(1000000000)
	'm':  i64(60000000000)
	'h':  i64(3600000000000)
}

// parse_duration reads a duration as Go's time.ParseDuration does: a
// sign, then numbers with units, such as 1h30m or 1.5s.
pub fn parse_duration(value string) ?time.Duration {
	mut s := value
	mut negative := false
	if s != '' && (s[0] == `-` || s[0] == `+`) {
		negative = s[0] == `-`
		s = s[1..]
	}
	if s == '0' {
		return time.Duration(0)
	}
	if s == '' {
		return none
	}
	mut total := f64(0)
	for s != '' {
		mut i := 0
		for i < s.len && (s[i].is_digit() || s[i] == `.`) {
			i++
		}
		if i == 0 || s[..i] == '.' {
			return none
		}
		number := s[..i].f64()
		s = s[i..]
		mut j := 0
		for j < s.len && !(s[j].is_digit() || s[j] == `.`) {
			j++
		}
		unit := s[..j]
		s = s[j..]
		scale := duration_units[unit] or { return none }
		total += number * f64(scale)
	}
	if total > 9.223372036854775807e18 {
		return none
	}
	return time.Duration(if negative { -i64(total) } else { i64(total) })
}

// duration_text writes a duration as Go's time.Duration.String does.
pub fn duration_text(d time.Duration) string {
	mut n := i64(d)
	if n == 0 {
		return '0s'
	}
	negative := n < 0
	if negative {
		n = -n
	}
	mut out := ''
	if n < 1000000000 {
		// Below a second: the largest unit that keeps a whole part.
		unit, scale := if n < 1000 {
			'ns', i64(1)
		} else if n < 1000000 {
			'µs', i64(1000)
		} else {
			'ms', i64(1000000)
		}
		out = fraction(n, scale) + unit
	} else {
		hours := n / 3600000000000
		minutes := n / 60000000000 % 60
		rest := n % 60000000000
		if hours > 0 {
			out += '${hours}h'
		}
		if hours > 0 || minutes > 0 {
			out += '${minutes}m'
		}
		out += fraction(rest, 1000000000) + 's'
	}
	return if negative { '-' + out } else { out }
}

// fraction writes n / scale with the fraction's trailing zeros left out.
fn fraction(n i64, scale i64) string {
	whole := n / scale
	mut part := (n % scale).str()
	if scale == 1 || n % scale == 0 {
		return whole.str()
	}
	width := scale.str().len - 1
	part = '0'.repeat(width - part.len) + part
	return '${whole}.${part.trim_right('0')}'
}

// Flagged is a command that declares options, which Laravel parses before
// it runs, lists in its help, and refuses, with status 2, when they're
// wrong. Every command has -q, -v, -vv, -vvv, -n and -h already.
pub interface Flagged {
	flags(mut f Flags)
}

// WithArguments is a command that takes positional arguments, which run
// reads from the console's args. A command without it takes none.
pub interface WithArguments {
	arguments() []Argument
}

// Aliased is a command that also runs by other names, which help shows.
pub interface Aliased {
	aliases() []string
}

// Trapping is a command that traps signals: they reach the console's
// signals instead of canceling its context. One that traps SIGINT or
// SIGTERM stops itself, even at a second Ctrl+C.
pub interface Trapping {
	signals() []os.Signal
}

// flag_value returns an option's value as given, or its default.
fn (c &Console) flag_value(name string) string {
	if value := c.options[name] {
		return value
	}
	if flag := c.flags.lookup(name) {
		return flag.default_value
	}
	return ''
}

// flag_bool returns a declared option given or not, such as --force.
pub fn (c &Console) flag_bool(name string) bool {
	return parse_bool(c.flag_value(name)) or { false }
}

// flag_string returns a declared option's text, or its default.
pub fn (c &Console) flag_string(name string) string {
	return c.flag_value(name)
}

// flag_int returns a declared option's whole number, or its default.
pub fn (c &Console) flag_int(name string) int {
	return int(parse_go_int(c.flag_value(name)) or { 0 })
}

// flag_float returns a declared option's number, or its default.
pub fn (c &Console) flag_float(name string) f64 {
	return parse_go_float(c.flag_value(name)) or { 0 }
}

// flag_duration returns a declared option's duration, or its default.
pub fn (c &Console) flag_duration(name string) time.Duration {
	return parse_duration(c.flag_value(name)) or { 0 }
}

// signal_name names a signal as people read it, such as interrupt or
// hangup, as the Go port prints a signal.
pub fn signal_name(sig os.Signal) string {
	return match sig {
		.hup { 'hangup' }
		.int { 'interrupt' }
		.quit { 'quit' }
		.term { 'terminated' }
		.kill { 'killed' }
		.usr1 { 'user defined signal 1' }
		.usr2 { 'user defined signal 2' }
		.pipe { 'broken pipe' }
		.alrm { 'alarm clock' }
		.chld { 'child exited' }
		.cont { 'continued' }
		.stop { 'stopped (signal)' }
		.tstp { 'stopped' }
		.winch { 'window changed' }
		else { 'signal ${int(sig)}' }
	}
}
