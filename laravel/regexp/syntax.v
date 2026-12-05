module regexp

import strings
import laravel.unicode

// The parser is a port of Go's regexp/syntax parser (Go 1.27) with Go's
// default Perl flags. It keeps Go's tree rewrites (literal strings,
// factored alternations, merged classes) and Go's size, height and rune
// limits, so a pattern parses, or fails with the same error, exactly as
// it does in Go.

// SyntaxError reports a pattern that doesn't parse.
pub struct SyntaxError {
	Error
pub:
	code string
	expr string
}

// msg describes the error as Go does.
pub fn (e SyntaxError) msg() string {
	return 'error parsing regexp: ${e.code}: `${e.expr}`'
}

const err_invalid_char_class = 'invalid character class'
const err_invalid_char_range = 'invalid character class range'
const err_invalid_escape = 'invalid escape sequence'
const err_invalid_named_capture = 'invalid named capture'
const err_invalid_perl_op = 'invalid or unsupported Perl syntax'
const err_invalid_repeat_op = 'invalid nested repetition operator'
const err_invalid_repeat_size = 'invalid repeat count'
const err_invalid_utf8 = 'invalid UTF-8'
const err_missing_bracket = 'missing closing ]'
const err_missing_paren = 'missing closing )'
const err_missing_repeat_argument = 'missing argument to repetition operator'
const err_trailing_backslash = 'trailing backslash at end of expression'
const err_unexpected_paren = 'unexpected )'
const err_nesting_depth = 'expression nests too deeply'
const err_large = 'expression too large'

fn syntax_error(code string, expr string) IError {
	return SyntaxError{
		code: code
		expr: expr
	}
}

// Parse flags, with Go's values.
const fold_case = u16(1)
const class_nl = u16(4)
const dot_nl = u16(8)
const one_line = u16(16)
const non_greedy = u16(32)
const perl_x = u16(64)
const unicode_groups = u16(128)
const was_dollar = u16(256)
const perl_flags = class_nl | one_line | perl_x | unicode_groups

// Op is a node's operator, in Go's order: the parser compares them.
enum Op {
	no_match
	empty_match
	literal
	char_class
	any_char_not_nl
	any_char
	begin_line
	end_line
	begin_text
	end_text
	word_boundary
	no_word_boundary
	capture
	star
	plus
	quest
	repeat
	concat
	alternate
	// Pseudo-ops that live on the parse stack only.
	left_paren
	vertical_bar
}

fn (o Op) is_pseudo() bool {
	return int(o) >= int(Op.left_paren)
}

@[heap]
struct Node {
mut:
	op    Op
	flags u16
	// runes is a literal's string, or a class as lo, hi pairs.
	runes []rune
	subs  []&Node
	min   int
	max   int
	cap   int
	name  string
}

const max_height = 1000
const max_size = i64((128 << 20) / 40)
const max_runes = (128 << 20) / 4
const min_fold = rune(0x0041)
const max_fold = rune(0x1e943)

struct Parser {
	whole string
mut:
	flags      u16
	stack      []&Node
	free       []&Node
	nodes      []&Node
	num_cap    int
	num_regexp int
	num_runes  int
	repeats    i64
	height     map[u64]int
	height_on  bool
	size       map[u64]i64
	size_on    bool
}

fn node_key(n &Node) u64 {
	return u64(voidptr(n))
}

// new_node takes a node from the free list or allocates one; Go counts
// the allocations for its limits.
fn (mut p Parser) new_node(op Op) &Node {
	if p.free.len > 0 {
		mut re := p.free.pop()
		re.op = op
		re.flags = 0
		re.runes = []rune{}
		re.subs = []&Node{}
		re.min = 0
		re.max = 0
		re.cap = 0
		re.name = ''
		return re
	}
	re := &Node{
		op: op
	}
	p.num_regexp++
	// The parser holds every node, as Go's maps keyed by node do.
	p.nodes << re
	return re
}

fn (mut p Parser) reuse(re &Node) {
	if p.height_on {
		p.height.delete(node_key(re))
	}
	p.free << re
}

fn (mut p Parser) check_limits(re &Node) ! {
	if p.num_runes > max_runes {
		return syntax_error(err_large, p.whole)
	}
	p.check_size(re)!
	p.check_height(re)!
}

fn (mut p Parser) check_size(re &Node) ! {
	if !p.size_on {
		if p.repeats == 0 {
			p.repeats = 1
		}
		if re.op == .repeat {
			mut n := re.max
			if n == -1 {
				n = re.min
			}
			if n <= 0 {
				n = 1
			}
			if i64(n) > max_size / p.repeats {
				p.repeats = max_size
			} else {
				p.repeats *= i64(n)
			}
		}
		if i64(p.num_regexp) < max_size / p.repeats {
			return
		}
		p.size_on = true
		for s in p.stack.clone() {
			p.check_size(s)!
		}
	}
	if p.calc_size(re, true) > max_size {
		return syntax_error(err_large, p.whole)
	}
}

fn (mut p Parser) calc_size(re &Node, force bool) i64 {
	if !force {
		if s := p.size[node_key(re)] {
			return s
		}
	}
	mut size := i64(0)
	match re.op {
		.literal {
			size = re.runes.len
		}
		.capture, .star {
			size = 2 + p.calc_size(re.subs[0], false)
		}
		.plus, .quest {
			size = 1 + p.calc_size(re.subs[0], false)
		}
		.concat {
			for sub in re.subs {
				size += p.calc_size(sub, false)
			}
		}
		.alternate {
			for sub in re.subs {
				size += p.calc_size(sub, false)
			}
			if re.subs.len > 1 {
				size += re.subs.len - 1
			}
		}
		.repeat {
			sub := p.calc_size(re.subs[0], false)
			if re.max == -1 {
				if re.min == 0 {
					size = 2 + sub
				} else {
					size = 1 + i64(re.min) * sub
				}
			} else {
				size = i64(re.max) * sub + i64(re.max - re.min)
			}
		}
		else {}
	}
	if size < 1 {
		size = 1
	}
	p.size[node_key(re)] = size
	return size
}

fn (mut p Parser) check_height(re &Node) ! {
	if p.num_regexp < max_height {
		return
	}
	if !p.height_on {
		p.height_on = true
		for s in p.stack.clone() {
			p.check_height(s)!
		}
	}
	if p.calc_height(re, true) > max_height {
		return syntax_error(err_nesting_depth, p.whole)
	}
}

fn (mut p Parser) calc_height(re &Node, force bool) int {
	if !force {
		if h := p.height[node_key(re)] {
			return h
		}
	}
	mut h := 1
	for sub in re.subs {
		hsub := p.calc_height(sub, false)
		if h < 1 + hsub {
			h = 1 + hsub
		}
	}
	p.height[node_key(re)] = h
	return h
}

// push puts a node on the parse stack, turning one-rune classes into
// literals and joining literals into strings.
fn (mut p Parser) push(re_in &Node) ! {
	mut re := unsafe { re_in }
	p.num_runes += re.runes.len
	if re.op == .char_class && re.runes.len == 2 && re.runes[0] == re.runes[1] {
		if p.maybe_concat(i32(re.runes[0]), p.flags & ~fold_case) {
			return
		}
		re.op = .literal
		re.runes = [re.runes[0]]
		re.flags = p.flags & ~fold_case
	} else if (re.op == .char_class && re.runes.len == 4 && re.runes[0] == re.runes[1]
		&& re.runes[2] == re.runes[3] && simple_fold(re.runes[0]) == re.runes[2]
		&& simple_fold(re.runes[2]) == re.runes[0])
		|| (re.op == .char_class && re.runes.len == 2 && re.runes[0] + 1 == re.runes[1]
		&& simple_fold(re.runes[0]) == re.runes[1] && simple_fold(re.runes[1]) == re.runes[0]) {
		// A case-insensitive rune like [Aa].
		if p.maybe_concat(i32(re.runes[0]), p.flags | fold_case) {
			return
		}
		re.op = .literal
		re.runes = [re.runes[0]]
		re.flags = p.flags | fold_case
	} else {
		p.maybe_concat(-1, 0)
	}
	p.stack << re
	p.check_limits(re)!
}

// maybe_concat joins the two literals on top of the stack. When r isn't
// -1 and a node is left over, it holds r with the given flags; the result
// reports that.
fn (mut p Parser) maybe_concat(r i32, flags u16) bool {
	n := p.stack.len
	if n < 2 {
		return false
	}
	mut re1 := p.stack[n - 1]
	mut re2 := p.stack[n - 2]
	if re1.op != .literal || re2.op != .literal || (re1.flags & fold_case) != (re2.flags & fold_case) {
		return false
	}
	re2.runes << re1.runes
	if r >= 0 {
		re1.runes = [rune(r)]
		re1.flags = flags
		return true
	}
	p.stack.delete_last()
	p.reuse(re1)
	return false
}

fn (mut p Parser) literal(r rune) ! {
	mut re := p.new_node(.literal)
	re.flags = p.flags
	mut c := r
	if p.flags & fold_case != 0 {
		c = min_fold_rune(c)
	}
	re.runes = [c]
	p.push(re)!
}

fn min_fold_rune(r rune) rune {
	if r < min_fold || r > max_fold {
		return r
	}
	mut m := r
	mut f := simple_fold(r)
	for f != r {
		if f < m {
			m = f
		}
		f = simple_fold(f)
	}
	return m
}

fn (mut p Parser) op(op Op) !&Node {
	mut re := p.new_node(op)
	re.flags = p.flags
	p.push(re)!
	return re
}

fn (mut p Parser) repeat(op Op, min int, max int, before string, after_in string, last_repeat string) !string {
	mut after := after_in
	mut flags := p.flags
	if p.flags & perl_x != 0 {
		if after.len > 0 && after[0] == `?` {
			after = after[1..]
			flags ^= non_greedy
		}
		if last_repeat != '' {
			return syntax_error(err_invalid_repeat_op, last_repeat[..last_repeat.len - after.len])
		}
	}
	n := p.stack.len
	if n == 0 {
		return syntax_error(err_missing_repeat_argument, before[..before.len - after.len])
	}
	sub := p.stack[n - 1]
	if sub.op.is_pseudo() {
		return syntax_error(err_missing_repeat_argument, before[..before.len - after.len])
	}
	mut re := p.new_node(op)
	re.min = min
	re.max = max
	re.flags = flags
	re.subs = [sub]
	p.stack[n - 1] = re
	p.check_limits(re)!
	if op == .repeat && (min >= 2 || max >= 2) && !repeat_is_valid(re, 1000) {
		return syntax_error(err_invalid_repeat_size, before[..before.len - after.len])
	}
	return after
}

// repeat_is_valid reports that nested repetitions don't make more than n
// copies of what they repeat.
fn repeat_is_valid(re &Node, n_in int) bool {
	mut n := n_in
	if re.op == .repeat {
		mut m := re.max
		if m == 0 {
			return true
		}
		if m < 0 {
			m = re.min
		}
		if m > n {
			return false
		}
		if m > 0 {
			n /= m
		}
	}
	for sub in re.subs {
		if !repeat_is_valid(sub, n) {
			return false
		}
	}
	return true
}

// concat replaces the nodes above the topmost | or ( with their
// concatenation.
fn (mut p Parser) concat() ! {
	p.maybe_concat(-1, 0)
	mut i := p.stack.len
	for i > 0 && !p.stack[i - 1].op.is_pseudo() {
		i--
	}
	subs := p.stack[i..].clone()
	p.stack = p.stack[..i].clone()
	if subs.len == 0 {
		p.push(p.new_node(.empty_match))!
		return
	}
	p.push(p.collapse(subs, .concat)!)!
}

// alternate replaces the nodes above the topmost ( with their
// alternation.
fn (mut p Parser) alternate() ! {
	mut i := p.stack.len
	for i > 0 && !p.stack[i - 1].op.is_pseudo() {
		i--
	}
	subs := p.stack[i..].clone()
	p.stack = p.stack[..i].clone()
	if subs.len > 0 {
		mut last := subs[subs.len - 1]
		clean_alt(mut last)
	}
	if subs.len == 0 {
		p.push(p.new_node(.no_match))!
		return
	}
	p.push(p.collapse(subs, .alternate)!)!
}

// clean_alt tidies a class bound for an alternation.
fn clean_alt(mut re Node) {
	if re.op == .char_class {
		re.runes = clean_class(re.runes)
		if re.runes.len == 2 && re.runes[0] == 0 && re.runes[1] == 0x10FFFF {
			re.runes = []rune{}
			re.op = .any_char
			return
		}
		if re.runes.len == 4 && re.runes[0] == 0 && re.runes[1] == `\n` - 1
			&& re.runes[2] == `\n` + 1 && re.runes[3] == 0x10FFFF {
			re.runes = []rune{}
			re.op = .any_char_not_nl
			return
		}
	}
}

// collapse applies op to subs, lifting the subs of nested op nodes.
fn (mut p Parser) collapse(subs []&Node, op Op) !&Node {
	if subs.len == 1 {
		return subs[0]
	}
	mut re := p.new_node(op)
	mut list := []&Node{}
	for sub in subs {
		if sub.op == op {
			list << sub.subs
			p.reuse(sub)
		} else {
			list << sub
		}
	}
	re.subs = list
	if op == .alternate {
		re.subs = p.factor(re.subs)!
		if re.subs.len == 1 {
			old := re
			re = re.subs[0]
			p.reuse(old)
		}
	}
	return re
}

// factor pulls common prefixes out of an alternation, as Go does:
// shared literal prefixes, then shared leading classes, then runs of
// classes merged into one, then runs of empty matches.
fn (mut p Parser) factor(sub_in []&Node) ![]&Node {
	if sub_in.len < 2 {
		return sub_in
	}
	mut sub := sub_in.clone()
	// Round 1: common literal prefixes.
	mut str := []rune{}
	mut strflags := u16(0)
	mut start := 0
	mut out := []&Node{}
	for i := 0; i <= sub.len; i++ {
		mut istr := []rune{}
		mut iflags := u16(0)
		if i < sub.len {
			istr, iflags = leading_string(sub[i])
			if iflags == strflags {
				mut same := 0
				for same < str.len && same < istr.len && str[same] == istr[same] {
					same++
				}
				if same > 0 {
					str = str[..same].clone()
					continue
				}
			}
		}
		if i == start {
		} else if i == start + 1 {
			out << sub[start]
		} else {
			mut prefix := p.new_node(.literal)
			prefix.flags = strflags
			prefix.runes = str.clone()
			for j in start .. i {
				sub[j] = p.remove_leading_string(sub[j], str.len)
				p.check_limits(sub[j])!
			}
			suffix := p.collapse(sub[start..i].clone(), .alternate)!
			mut re := p.new_node(.concat)
			re.subs = [prefix, suffix]
			out << re
		}
		start = i
		str = istr.clone()
		strflags = iflags
	}
	sub = out.clone()

	// Round 2: common leading classes, or fixed repeats of one.
	start = 0
	out = []&Node{}
	mut first := &Node(unsafe { nil })
	for i := 0; i <= sub.len; i++ {
		mut ifirst := &Node(unsafe { nil })
		if i < sub.len {
			ifirst = leading_regexp(sub[i])
			if !isnil(first) && node_equal(first, ifirst) && (is_char_class(first)
				|| (first.op == .repeat && first.min == first.max && is_char_class(first.subs[0]))) {
				continue
			}
		}
		if i == start {
		} else if i == start + 1 {
			out << sub[start]
		} else {
			prefix := first
			for j in start .. i {
				reuse := j != start
				sub[j] = p.remove_leading_regexp(sub[j], reuse)
				p.check_limits(sub[j])!
			}
			suffix := p.collapse(sub[start..i].clone(), .alternate)!
			mut re := p.new_node(.concat)
			re.subs = [prefix, suffix]
			out << re
		}
		start = i
		first = ifirst
	}
	sub = out.clone()

	// Round 3: runs of literals and classes become one class.
	start = 0
	out = []&Node{}
	for i := 0; i <= sub.len; i++ {
		if i < sub.len && is_char_class(sub[i]) {
			continue
		}
		if i == start {
		} else if i == start + 1 {
			out << sub[start]
		} else {
			mut most := start
			for j in start + 1 .. i {
				if int(sub[most].op) < int(sub[j].op)
					|| (sub[most].op == sub[j].op && sub[most].runes.len < sub[j].runes.len) {
					most = j
				}
			}
			sub[start], sub[most] = sub[most], sub[start]
			for j in start + 1 .. i {
				mut dst := sub[start]
				merge_char_class(mut dst, sub[j])
				p.reuse(sub[j])
			}
			mut dst := sub[start]
			clean_alt(mut dst)
			out << sub[start]
		}
		if i < sub.len {
			out << sub[i]
		}
		start = i + 1
	}
	sub = out.clone()

	// Round 4: runs of empty matches become one.
	out = []&Node{}
	for i in 0 .. sub.len {
		if i + 1 < sub.len && sub[i].op == .empty_match && sub[i + 1].op == .empty_match {
			continue
		}
		out << sub[i]
	}
	return out
}

fn leading_string(re_in &Node) ([]rune, u16) {
	mut re := unsafe { re_in }
	if re.op == .concat && re.subs.len > 0 {
		re = re.subs[0]
	}
	if re.op != .literal {
		return []rune{}, u16(0)
	}
	return re.runes.clone(), re.flags & fold_case
}

fn (mut p Parser) remove_leading_string(re_in &Node, n int) &Node {
	mut re := unsafe { re_in }
	if re.op == .concat && re.subs.len > 0 {
		sub := p.remove_leading_string(re.subs[0], n)
		re.subs[0] = sub
		if sub.op == .empty_match {
			p.reuse(sub)
			match re.subs.len {
				0, 1 {
					re.op = .empty_match
					re.subs = []&Node{}
				}
				2 {
					old := re
					re = re.subs[1]
					p.reuse(old)
				}
				else {
					re.subs = re.subs[1..].clone()
				}
			}
		}
		return re
	}
	if re.op == .literal {
		re.runes = re.runes[n..].clone()
		if re.runes.len == 0 {
			re.op = .empty_match
		}
	}
	return re
}

fn leading_regexp(re &Node) &Node {
	if re.op == .empty_match {
		return unsafe { nil }
	}
	if re.op == .concat && re.subs.len > 0 {
		sub := re.subs[0]
		if sub.op == .empty_match {
			return unsafe { nil }
		}
		return sub
	}
	return re
}

fn (mut p Parser) remove_leading_regexp(re_in &Node, reuse bool) &Node {
	mut re := unsafe { re_in }
	if re.op == .concat && re.subs.len > 0 {
		if reuse {
			p.reuse(re.subs[0])
		}
		re.subs = re.subs[1..].clone()
		match re.subs.len {
			0 {
				re.op = .empty_match
				re.subs = []&Node{}
			}
			1 {
				old := re
				re = re.subs[0]
				p.reuse(old)
			}
			else {}
		}
		return re
	}
	if reuse {
		p.reuse(re)
	}
	return p.new_node(.empty_match)
}

// node_equal is Go's Regexp.Equal.
fn node_equal(x &Node, y &Node) bool {
	if isnil(x) || isnil(y) {
		return isnil(x) && isnil(y)
	}
	if x.op != y.op {
		return false
	}
	match x.op {
		.end_text {
			if x.flags & was_dollar != y.flags & was_dollar {
				return false
			}
		}
		.literal, .char_class {
			return x.flags & fold_case == y.flags & fold_case && x.runes == y.runes
		}
		.alternate, .concat {
			if x.subs.len != y.subs.len {
				return false
			}
			for i in 0 .. x.subs.len {
				if !node_equal(x.subs[i], y.subs[i]) {
					return false
				}
			}
		}
		.star, .plus, .quest {
			if x.flags & non_greedy != y.flags & non_greedy || !node_equal(x.subs[0], y.subs[0]) {
				return false
			}
		}
		.repeat {
			if x.flags & non_greedy != y.flags & non_greedy || x.min != y.min || x.max != y.max
				|| !node_equal(x.subs[0], y.subs[0]) {
				return false
			}
		}
		.capture {
			if x.cap != y.cap || x.name != y.name || !node_equal(x.subs[0], y.subs[0]) {
				return false
			}
		}
		else {}
	}
	return true
}

// is_char_class reports that re can be written as a class.
fn is_char_class(re &Node) bool {
	return (re.op == .literal && re.runes.len == 1) || re.op == .char_class
		|| re.op == .any_char_not_nl || re.op == .any_char
}

fn match_rune(re &Node, r rune) bool {
	match re.op {
		.literal {
			return re.runes.len == 1 && re.runes[0] == r
		}
		.char_class {
			for i := 0; i < re.runes.len; i += 2 {
				if re.runes[i] <= r && r <= re.runes[i + 1] {
					return true
				}
			}
			return false
		}
		.any_char_not_nl {
			return r != `\n`
		}
		.any_char {
			return true
		}
		else {
			return false
		}
	}
}

// merge_char_class makes dst match what src matches too.
fn merge_char_class(mut dst Node, src &Node) {
	match dst.op {
		.any_char {}
		.any_char_not_nl {
			if match_rune(src, `\n`) {
				dst.op = .any_char
			}
		}
		.char_class {
			if src.op == .literal {
				append_literal(mut dst.runes, src.runes[0], src.flags)
			} else {
				append_class(mut dst.runes, src.runes)
			}
		}
		.literal {
			if src.runes[0] == dst.runes[0] && src.flags == dst.flags {
				return
			}
			dst.op = .char_class
			first := dst.runes[0]
			mut runes := []rune{}
			append_literal(mut runes, first, dst.flags)
			append_literal(mut runes, src.runes[0], src.flags)
			dst.runes = runes
		}
		else {}
	}
}

fn (mut p Parser) parse_vertical_bar() ! {
	p.concat()!
	if !p.swap_vertical_bar() {
		p.op(.vertical_bar)!
	}
}

// swap_vertical_bar keeps the | marker on top of the stack, merging
// classes on both sides of it.
fn (mut p Parser) swap_vertical_bar() bool {
	n := p.stack.len
	if n >= 3 && p.stack[n - 2].op == .vertical_bar && is_char_class(p.stack[n - 1])
		&& is_char_class(p.stack[n - 3]) {
		mut re1 := p.stack[n - 1]
		mut re3 := p.stack[n - 3]
		if int(re1.op) > int(re3.op) {
			re1, re3 = re3, re1
			p.stack[n - 3] = re3
		}
		merge_char_class(mut re3, re1)
		p.reuse(re1)
		p.stack.delete_last()
		return true
	}
	if n >= 2 {
		re1 := p.stack[n - 1]
		re2 := p.stack[n - 2]
		if re2.op == .vertical_bar {
			if n >= 3 {
				mut below := p.stack[n - 3]
				clean_alt(mut below)
			}
			p.stack[n - 2] = re1
			p.stack[n - 1] = re2
			return true
		}
	}
	return false
}

fn (mut p Parser) parse_right_paren() ! {
	p.concat()!
	if p.swap_vertical_bar() {
		p.stack.delete_last()
	}
	p.alternate()!
	n := p.stack.len
	if n < 2 {
		return syntax_error(err_unexpected_paren, p.whole)
	}
	re1 := p.stack[n - 1]
	mut re2 := p.stack[n - 2]
	p.stack = p.stack[..n - 2].clone()
	if re2.op != .left_paren {
		return syntax_error(err_unexpected_paren, p.whole)
	}
	p.flags = re2.flags
	if re2.cap == 0 {
		p.push(re1)!
	} else {
		re2.op = .capture
		re2.subs = [re1]
		p.push(re2)!
	}
}

fn (mut p Parser) parse_perl_flags(s string) !string {
	mut t := s
	starts_with_p := t.len > 4 && t[2] == `P` && t[3] == `<`
	starts_with_name := t.len > 3 && t[2] == `<`
	if starts_with_p || starts_with_name {
		expr_start := if starts_with_name { 3 } else { 4 }
		end := t.index_u8(`>`)
		if end < 0 {
			check_utf8(t)!
			return syntax_error(err_invalid_named_capture, s)
		}
		capture := t[..end + 1]
		name := t[expr_start..end]
		check_utf8(name)!
		if !is_valid_capture_name(name) {
			return syntax_error(err_invalid_named_capture, capture)
		}
		p.num_cap++
		mut re := p.op(.left_paren)!
		re.cap = p.num_cap
		re.name = name
		return t[end + 1..]
	}
	t = t[2..]
	mut flags := p.flags
	mut sign := 1
	mut saw_flag := false
	for t != '' {
		c, rest := next_rune(t)!
		t = rest
		match c {
			`i` {
				flags |= fold_case
				saw_flag = true
			}
			`m` {
				flags &= ~one_line
				saw_flag = true
			}
			`s` {
				flags |= dot_nl
				saw_flag = true
			}
			`U` {
				flags |= non_greedy
				saw_flag = true
			}
			`-` {
				if sign < 0 {
					break
				}
				sign = -1
				flags = ~flags
				saw_flag = false
			}
			`:`, `)` {
				if sign < 0 {
					if !saw_flag {
						break
					}
					flags = ~flags
				}
				if c == `:` {
					p.op(.left_paren)!
				}
				p.flags = flags
				return t
			}
			else {
				break
			}
		}
	}
	return syntax_error(err_invalid_perl_op, s[..s.len - t.len])
}

fn is_valid_capture_name(name string) bool {
	if name == '' {
		return false
	}
	for c in runes_of(name) {
		if c != `_` && !is_alnum(c) {
			return false
		}
	}
	return true
}

fn is_alnum(c rune) bool {
	return (c >= `0` && c <= `9`) || (c >= `A` && c <= `Z`) || (c >= `a` && c <= `z`)
}

// parse parses a pattern with Go's Perl flags.
fn parse(s string) !&Node {
	mut p := Parser{
		whole: s
		flags: perl_flags
	}
	mut t := s
	mut last_repeat := ''
	for t != '' {
		mut repeat := ''
		c0 := t[0]
		match c0 {
			`(` {
				if p.flags & perl_x != 0 && t.len >= 2 && t[1] == `?` {
					t = p.parse_perl_flags(t)!
				} else {
					p.num_cap++
					mut re := p.op(.left_paren)!
					re.cap = p.num_cap
					t = t[1..]
				}
			}
			`|` {
				p.parse_vertical_bar()!
				t = t[1..]
			}
			`)` {
				p.parse_right_paren()!
				t = t[1..]
			}
			`^` {
				if p.flags & one_line != 0 {
					p.op(.begin_text)!
				} else {
					p.op(.begin_line)!
				}
				t = t[1..]
			}
			`$` {
				if p.flags & one_line != 0 {
					mut re := p.op(.end_text)!
					re.flags |= was_dollar
				} else {
					p.op(.end_line)!
				}
				t = t[1..]
			}
			`.` {
				if p.flags & dot_nl != 0 {
					p.op(.any_char)!
				} else {
					p.op(.any_char_not_nl)!
				}
				t = t[1..]
			}
			`[` {
				t = p.parse_class(t)!
			}
			`*`, `+`, `?` {
				before := t
				op := match c0 {
					`*` { Op.star }
					`+` { Op.plus }
					else { Op.quest }
				}
				t = p.repeat(op, 0, 0, before, t[1..], last_repeat)!
				repeat = before
			}
			`{` {
				before := t
				min, max, after, ok := parse_repeat(t)
				if !ok {
					p.literal(`{`)!
					t = t[1..]
				} else {
					if min < 0 || min > 1000 || max > 1000 || (max >= 0 && min > max) {
						return syntax_error(err_invalid_repeat_size, before[..before.len - after.len])
					}
					t = p.repeat(.repeat, min, max, before, after, last_repeat)!
					repeat = before
				}
			}
			`\\` {
				t = p.parse_backslash(t)!
			}
			else {
				c, rest := next_rune(t)!
				p.literal(c)!
				t = rest
			}
		}
		last_repeat = repeat
	}
	p.concat()!
	if p.swap_vertical_bar() {
		p.stack.delete_last()
	}
	p.alternate()!
	if p.stack.len != 1 {
		return syntax_error(err_missing_paren, s)
	}
	return p.stack[0]
}

fn (mut p Parser) parse_backslash(t string) !string {
	if p.flags & perl_x != 0 && t.len >= 2 {
		match t[1] {
			`A` {
				p.op(.begin_text)!
				return t[2..]
			}
			`b` {
				p.op(.word_boundary)!
				return t[2..]
			}
			`B` {
				p.op(.no_word_boundary)!
				return t[2..]
			}
			`C` {
				return syntax_error(err_invalid_escape, t[..2])
			}
			`Q` {
				rest := t[2..]
				mut lit := rest
				mut after := ''
				i := rest.index('\\E') or { -1 }
				if i >= 0 {
					lit = rest[..i]
					after = rest[i + 2..]
				}
				for lit != '' {
					c, r := next_rune(lit)!
					p.literal(c)!
					lit = r
				}
				return after
			}
			`z` {
				p.op(.end_text)!
				return t[2..]
			}
			else {}
		}
	}
	mut re := p.new_node(.char_class)
	re.flags = p.flags
	if t.len >= 2 && (t[1] == `p` || t[1] == `P`) {
		r, rest, found := p.parse_unicode_class(t, []rune{})!
		if found {
			re.runes = r
			p.push(re)!
			return rest
		}
	}
	r, rest, found := p.parse_perl_class_escape(t, []rune{})
	if found {
		re.runes = r
		p.push(re)!
		return rest
	}
	p.reuse(re)
	c, rest2 := parse_escape(t)!
	p.literal(c)!
	return rest2
}

// parse_repeat reads {min,max}; max is -1 for {min,}. ok is false when
// the text isn't a repetition.
fn parse_repeat(s_in string) (int, int, string, bool) {
	mut s := s_in
	if s == '' || s[0] != `{` {
		return 0, 0, '', false
	}
	s = s[1..]
	mut min, rest, ok1 := parse_int(s)
	if !ok1 {
		return 0, 0, '', false
	}
	s = rest
	if s == '' {
		return 0, 0, '', false
	}
	mut max := 0
	if s[0] != `,` {
		max = min
	} else {
		s = s[1..]
		if s == '' {
			return 0, 0, '', false
		}
		if s[0] == `}` {
			max = -1
		} else {
			m, rest2, ok2 := parse_int(s)
			if !ok2 {
				return 0, 0, '', false
			}
			max = m
			s = rest2
			if max < 0 {
				min = -1
			}
		}
	}
	if s == '' || s[0] != `}` {
		return 0, 0, '', false
	}
	return min, max, s[1..], true
}

fn parse_int(s string) (int, string, bool) {
	if s == '' || s[0] < `0` || s[0] > `9` {
		return 0, '', false
	}
	if s.len >= 2 && s[0] == `0` && s[1] >= `0` && s[1] <= `9` {
		return 0, '', false
	}
	mut i := 0
	for i < s.len && s[i] >= `0` && s[i] <= `9` {
		i++
	}
	mut n := 0
	for k in 0 .. i {
		if n >= 100_000_000 {
			n = -1
			break
		}
		n = n * 10 + int(s[k] - `0`)
	}
	return n, s[i..], true
}

// next_rune reads the next character of a pattern, failing on invalid
// UTF-8.
fn next_rune(s string) !(rune, string) {
	c, size := decode_rune(s, 0)
	if c == 0xFFFD && size == 1 {
		return syntax_error(err_invalid_utf8, s)
	}
	return c, s[size..]
}

fn check_utf8(s string) ! {
	mut t := s
	for t != '' {
		_, rest := next_rune(t)!
		t = rest
	}
}

fn unhex(c rune) int {
	return if c >= `0` && c <= `9` {
		int(c - `0`)
	} else if c >= `a` && c <= `f` {
		int(c - `a`) + 10
	} else if c >= `A` && c <= `F` {
		int(c - `A`) + 10
	} else {
		-1
	}
}

fn parse_escape(s string) !(rune, string) {
	mut t := s[1..]
	if t == '' {
		return syntax_error(err_trailing_backslash, '')
	}
	mut c, rest := next_rune(t)!
	t = rest
	match c {
		`1`, `2`, `3`, `4`, `5`, `6`, `7`, `0` {
			if c != `0` && (t == '' || t[0] < `0` || t[0] > `7`) {
				return syntax_error(err_invalid_escape, s[..s.len - t.len])
			}
			mut r := c - `0`
			for _ in 1 .. 3 {
				if t == '' || t[0] < `0` || t[0] > `7` {
					break
				}
				r = r * 8 + rune(t[0]) - `0`
				t = t[1..]
			}
			return r, t
		}
		`x` {
			if t == '' {
				return syntax_error(err_invalid_escape, s[..s.len - t.len])
			}
			c, t = next_rune(t)!
			if c == `{` {
				mut nhex := 0
				mut r := rune(0)
				for {
					if t == '' {
						return syntax_error(err_invalid_escape, s[..s.len - t.len])
					}
					c, t = next_rune(t)!
					if c == `}` {
						break
					}
					v := unhex(c)
					if v < 0 {
						return syntax_error(err_invalid_escape, s[..s.len - t.len])
					}
					r = r * 16 + v
					if r > 0x10FFFF {
						return syntax_error(err_invalid_escape, s[..s.len - t.len])
					}
					nhex++
				}
				if nhex == 0 {
					return syntax_error(err_invalid_escape, s[..s.len - t.len])
				}
				return r, t
			}
			x := unhex(c)
			if t == '' {
				return syntax_error(err_invalid_escape, s[..s.len - t.len])
			}
			c, t = next_rune(t)!
			y := unhex(c)
			if x < 0 || y < 0 {
				return syntax_error(err_invalid_escape, s[..s.len - t.len])
			}
			return x * 16 + y, t
		}
		`a` {
			return 7, t
		}
		`f` {
			return 12, t
		}
		`n` {
			return 10, t
		}
		`r` {
			return 13, t
		}
		`t` {
			return 9, t
		}
		`v` {
			return 11, t
		}
		else {
			if c < 0x80 && !is_alnum(c) {
				return c, t
			}
		}
	}
	return syntax_error(err_invalid_escape, s[..s.len - t.len])
}

struct CharGroup {
	sign  int
	class []rune
}

const perl_groups = {
	'\\d': CharGroup{1, [rune(0x30), 0x39]}
	'\\D': CharGroup{-1, [rune(0x30), 0x39]}
	'\\s': CharGroup{1, [rune(0x9), 0xa, 0xc, 0xd, 0x20, 0x20]}
	'\\S': CharGroup{-1, [rune(0x9), 0xa, 0xc, 0xd, 0x20, 0x20]}
	'\\w': CharGroup{1, [rune(0x30), 0x39, 0x41, 0x5a, 0x5f, 0x5f, 0x61, 0x7a]}
	'\\W': CharGroup{-1, [rune(0x30), 0x39, 0x41, 0x5a, 0x5f, 0x5f, 0x61, 0x7a]}
}

const posix_classes = {
	'alnum':  [rune(0x30), 0x39, 0x41, 0x5a, 0x61, 0x7a]
	'alpha':  [rune(0x41), 0x5a, 0x61, 0x7a]
	'ascii':  [rune(0x0), 0x7f]
	'blank':  [rune(0x9), 0x9, 0x20, 0x20]
	'cntrl':  [rune(0x0), 0x1f, 0x7f, 0x7f]
	'digit':  [rune(0x30), 0x39]
	'graph':  [rune(0x21), 0x7e]
	'lower':  [rune(0x61), 0x7a]
	'print':  [rune(0x20), 0x7e]
	'punct':  [rune(0x21), 0x2f, 0x3a, 0x40, 0x5b, 0x60, 0x7b, 0x7e]
	'space':  [rune(0x9), 0xd, 0x20, 0x20]
	'upper':  [rune(0x41), 0x5a]
	'word':   [rune(0x30), 0x39, 0x41, 0x5a, 0x5f, 0x5f, 0x61, 0x7a]
	'xdigit': [rune(0x30), 0x39, 0x41, 0x46, 0x61, 0x66]
}


fn (p &Parser) parse_perl_class_escape(s string, r []rune) ([]rune, string, bool) {
	if p.flags & perl_x == 0 || s.len < 2 || s[0] != `\\` {
		return r, s, false
	}
	g := perl_groups[s[..2]] or { return r, s, false }
	return p.append_group(r, g), s[2..], true
}

// parse_named_class reads [:alpha:] and the like; found is false when
// the text isn't one.
fn (p &Parser) parse_named_class(s string, r []rune) !([]rune, string, bool) {
	if s.len < 2 || s[0] != `[` || s[1] != `:` {
		return r, s, false
	}
	i := s[2..].index(':]') or { return r, s, false }
	name := s[..i + 4]
	rest := s[i + 4..]
	inner := name[2..name.len - 2]
	negated := inner.starts_with('^')
	key := if negated { inner[1..] } else { inner }
	class := posix_classes[key] or { return syntax_error(err_invalid_char_range, name) }
	return p.append_group(r, CharGroup{
		sign:  if negated { -1 } else { 1 }
		class: class
	}), rest, true
}

fn (p &Parser) append_group(r []rune, g CharGroup) []rune {
	mut out := r.clone()
	mut class := unsafe { g.class }
	if p.flags & fold_case != 0 {
		mut tmp := []rune{}
		for i := 0; i < g.class.len; i += 2 {
			append_folded_range(mut tmp, g.class[i], g.class[i + 1])
		}
		class = clean_class(tmp)
	}
	if g.sign < 0 {
		append_negated_class(mut out, class)
	} else {
		append_class(mut out, class)
	}
	return out
}

// canonical_name writes a Unicode class name as Go 1.27 compares them:
// separators dropped, the first letter upper case and the rest lower
// case.
fn canonical_name(name string) string {
	mut b := strings.new_builder(name.len)
	mut first := true
	for i in 0 .. name.len {
		mut c := name[i]
		if c == `_` || c == `-` || c == ` ` {
			continue
		}
		if first {
			if c >= `a` && c <= `z` {
				c -= 32
			}
			first = false
		} else if c >= `A` && c <= `Z` {
			c += 32
		}
		b.write_u8(c)
	}
	return b.str()
}

struct UnicodeTable {
	tab      []rune
	fold     []rune
	has_fold bool
	sign     int
}

const any_table = [rune(0), 0x10FFFF]
const ascii_table = [rune(0), 0x7F]
const ascii_fold_table = [rune(0), 0x7F, 0x017F, 0x017F, 0x212A, 0x212A]

fn unicode_table(raw string) ?UnicodeTable {
	name := canonical_name(raw)
	match name {
		'Any' {
			return UnicodeTable{any_table, any_table, true, 1}
		}
		'Assigned' {
			// Assigned is Cn (unassigned) inverted.
			cn := categories['Cn'] or { return none }
			return UnicodeTable{cn, cn, true, -1}
		}
		'Ascii' {
			return UnicodeTable{ascii_table, ascii_fold_table, true, 1}
		}
		'Lc' {
			return category_table('LC')
		}
		else {}
	}
	if name in categories {
		return category_table(name)
	}
	if name in scripts {
		return script_table(name)
	}
	for alias, actual in category_aliases {
		if canonical_name(alias) == name {
			return category_table(actual)
		}
	}
	for script, _ in scripts {
		if canonical_name(script) == name {
			return script_table(script)
		}
	}
	return none
}

fn category_table(name string) ?UnicodeTable {
	tab := categories[name] or { return none }
	if fold := fold_categories[name] {
		return UnicodeTable{tab, fold, true, 1}
	}
	return UnicodeTable{tab, []rune{}, false, 1}
}

fn script_table(name string) ?UnicodeTable {
	tab := scripts[name] or { return none }
	if fold := fold_scripts[name] {
		return UnicodeTable{tab, fold, true, 1}
	}
	return UnicodeTable{tab, []rune{}, false, 1}
}


// parse_unicode_class reads \pL, \p{Greek} and \P{...}; found is false
// when the text isn't one.
fn (p &Parser) parse_unicode_class(s string, r []rune) !([]rune, string, bool) {
	if p.flags & unicode_groups == 0 || s.len < 2 || s[0] != `\\` || (s[1] != `p` && s[1] != `P`) {
		return r, s, false
	}
	mut sign := if s[1] == `P` { -1 } else { 1 }
	c, t0 := next_rune(s[2..])!
	mut t := t0
	mut seq := ''
	mut name := ''
	if c != `{` {
		seq = s[..s.len - t.len]
		name = seq[2..]
	} else {
		end := s.index_u8(`}`)
		if end < 0 {
			check_utf8(s)!
			return syntax_error(err_invalid_char_range, s)
		}
		seq = s[..end + 1]
		t = s[end + 1..]
		name = s[3..end]
		check_utf8(name)!
	}
	if name != '' && name[0] == `^` {
		sign = -sign
		name = name[1..]
	}
	table := unicode_table(name) or { return syntax_error(err_invalid_char_range, seq) }
	if table.sign < 0 {
		sign = -sign
	}
	mut out := r.clone()
	mut class := unsafe { table.tab }
	if p.flags & fold_case != 0 && table.has_fold {
		mut tmp := []rune{}
		append_class(mut tmp, table.tab)
		append_class(mut tmp, table.fold)
		class = clean_class(tmp)
	}
	if sign > 0 {
		append_class(mut out, class)
	} else {
		append_negated_class(mut out, class)
	}
	return out, t, true
}

fn (mut p Parser) parse_class(s string) !string {
	mut t := s[1..]
	mut re := p.new_node(.char_class)
	re.flags = p.flags
	mut class := []rune{}
	mut sign := 1
	if t != '' && t[0] == `^` {
		sign = -1
		t = t[1..]
		if p.flags & class_nl == 0 {
			class << [rune(`\n`), `\n`]
		}
	}
	mut first := true
	for t == '' || t[0] != `]` || first {
		if t != '' && t[0] == `-` && p.flags & perl_x == 0 && !first && (t.len == 1 || t[1] != `]`) {
			_, size := decode_rune(t, 1)
			return syntax_error(err_invalid_char_range, t[..1 + size])
		}
		first = false
		if t.len > 2 && t[0] == `[` && t[1] == `:` {
			nclass, nt, found := p.parse_named_class(t, class)!
			if found {
				class = nclass.clone()
				t = nt
				continue
			}
		}
		uclass, ut, ufound := p.parse_unicode_class(t, class)!
		if ufound {
			class = uclass.clone()
			t = ut
			continue
		}
		pclass, pt, pfound := p.parse_perl_class_escape(t, class)
		if pfound {
			class = pclass.clone()
			t = pt
			continue
		}
		rng := t
		lo, rest := parse_class_char(t, s)!
		t = rest
		mut hi := lo
		if t.len >= 2 && t[0] == `-` && t[1] != `]` {
			t = t[1..]
			h, rest2 := parse_class_char(t, s)!
			hi = h
			t = rest2
			if hi < lo {
				return syntax_error(err_invalid_char_range, rng[..rng.len - t.len])
			}
		}
		if p.flags & fold_case == 0 {
			append_range(mut class, lo, hi)
		} else {
			append_folded_range(mut class, lo, hi)
		}
	}
	t = t[1..]
	class = clean_class(class)
	if sign < 0 {
		class = negate_class(class)
	}
	re.runes = class
	p.push(re)!
	return t
}

fn parse_class_char(s string, whole string) !(rune, string) {
	if s == '' {
		return syntax_error(err_missing_bracket, whole)
	}
	if s[0] == `\\` {
		return parse_escape(s)
	}
	return next_rune(s)
}

// clean_class sorts a class's ranges and merges those that overlap or
// touch.
fn clean_class(r []rune) []rune {
	if r.len < 2 {
		return r.clone()
	}
	mut pairs := [][2]rune{cap: r.len / 2}
	for i := 0; i < r.len; i += 2 {
		pairs << [r[i], r[i + 1]]!
	}
	pairs.sort_with_compare(fn (a &[2]rune, b &[2]rune) int {
		x := *a
		y := *b
		if x[0] != y[0] {
			return if x[0] < y[0] { -1 } else { 1 }
		}
		return if x[1] > y[1] {
			-1
		} else if x[1] < y[1] {
			1
		} else {
			0
		}
	})
	mut out := []rune{cap: r.len}
	for pr in pairs {
		if out.len >= 2 && pr[0] <= out[out.len - 1] + 1 {
			if pr[1] > out[out.len - 1] {
				out[out.len - 1] = pr[1]
			}
			continue
		}
		out << pr[0]
		out << pr[1]
	}
	return out
}

// negate_class returns the runes a clean class doesn't hold.
fn negate_class(class []rune) []rune {
	mut out := []rune{}
	append_negated_class(mut out, class)
	return out
}

fn append_literal(mut r []rune, x rune, flags u16) {
	if flags & fold_case != 0 {
		append_folded_range(mut r, x, x)
	} else {
		append_range(mut r, x, x)
	}
}

// append_range adds lo-hi to a class, widening one of its last two
// ranges when they overlap or touch, as Go does.
fn append_range(mut r []rune, lo rune, hi rune) {
	n := r.len
	for i := 2; i <= 4; i += 2 {
		if n >= i {
			rlo, rhi := r[n - i], r[n - i + 1]
			if lo <= rhi + 1 && rlo <= hi + 1 {
				if lo < rlo {
					r[n - i] = lo
				}
				if hi > rhi {
					r[n - i + 1] = hi
				}
				return
			}
		}
	}
	r << lo
	r << hi
}

fn append_class(mut r []rune, x []rune) {
	for i := 0; i < x.len; i += 2 {
		append_range(mut r, x[i], x[i + 1])
	}
}

fn append_negated_class(mut r []rune, x []rune) {
	mut next_lo := rune(0)
	for i := 0; i < x.len; i += 2 {
		lo, hi := x[i], x[i + 1]
		if lo > next_lo {
			append_range(mut r, next_lo, lo - 1)
		}
		next_lo = hi + 1
	}
	if next_lo <= 0x10FFFF {
		append_range(mut r, next_lo, 0x10FFFF)
	}
}

fn append_folded_range(mut r []rune, lo_in rune, hi_in rune) {
	mut lo := lo_in
	mut hi := hi_in
	if lo <= min_fold && hi >= max_fold {
		append_range(mut r, lo, hi)
		return
	}
	if hi < min_fold || lo > max_fold {
		append_range(mut r, lo, hi)
		return
	}
	if lo < min_fold {
		append_range(mut r, lo, min_fold - 1)
		lo = min_fold
	}
	if hi > max_fold {
		append_range(mut r, max_fold + 1, hi)
		hi = max_fold
	}
	for c := lo; c <= hi; c++ {
		append_range(mut r, c, c)
		mut f := simple_fold(c)
		for f != c {
			append_range(mut r, f, f)
			f = simple_fold(f)
		}
	}
}

// simple_fold returns the next rune of r's case orbit, as Go's
// unicode.SimpleFold does.
pub fn simple_fold(r rune) rune {
	if r > 0x10FFFF {
		return r
	}
	mut lo := 0
	mut hi := simple_folds.len / 2
	for lo < hi {
		m := (lo + hi) / 2
		v := simple_folds[2 * m]
		if v < r {
			lo = m + 1
		} else if v > r {
			hi = m
		} else {
			return simple_folds[2 * m + 1]
		}
	}
	l := unicode.to_lower(r)
	if l != r {
		return l
	}
	return unicode.to_upper(r)
}

fn decode_rune(s string, i int) (rune, int) {
	if i >= s.len {
		return 0xFFFD, 0
	}
	b0 := s[i]
	if b0 < 0x80 {
		return rune(b0), 1
	}
	mut need := 0
	mut r := u32(0)
	mut low := u32(0)
	if b0 & 0xE0 == 0xC0 {
		need, r, low = 1, u32(b0 & 0x1F), 0x80
	} else if b0 & 0xF0 == 0xE0 {
		need, r, low = 2, u32(b0 & 0x0F), 0x800
	} else if b0 & 0xF8 == 0xF0 {
		need, r, low = 3, u32(b0 & 0x07), 0x10000
	} else {
		return 0xFFFD, 1
	}
	if i + need >= s.len {
		return 0xFFFD, 1
	}
	for k in 1 .. need + 1 {
		c := s[i + k]
		if c & 0xC0 != 0x80 {
			return 0xFFFD, 1
		}
		r = (r << 6) | u32(c & 0x3F)
	}
	if r < low || r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) {
		return 0xFFFD, 1
	}
	return rune(r), need + 1
}

fn runes_of(s string) []rune {
	mut out := []rune{cap: s.len}
	mut i := 0
	for i < s.len {
		r, size := decode_rune(s, i)
		out << r
		i += size
	}
	return out
}
