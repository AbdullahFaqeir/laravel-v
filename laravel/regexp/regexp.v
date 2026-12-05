// Module regexp matches text against regular expressions written in the
// syntax of Go's regexp package (RE2), which the Go port of Laravel's
// regex rules uses: Perl-like syntax without lookarounds or
// backreferences, matched in time linear in the text.
module regexp

// Regexp is a compiled regular expression.
pub struct Regexp {
	expr  string
	insts []Inst
	start int
}

// compile parses a regular expression.
pub fn compile(expr string) !Regexp {
	root := parse(expr)!
	mut c := Compiler{}
	frag := c.compile(root)
	match_pc := c.emit(Inst{
		op: .match
	})
	c.patch(frag.out, match_pc)
	return Regexp{
		expr:  expr
		insts: c.insts
		start: frag.start
	}
}

// must_compile parses a regular expression and panics when it doesn't
// parse.
pub fn must_compile(expr string) Regexp {
	return compile(expr) or { panic('regexp: Compile(${quote(expr)}): ${err.msg()}') }
}

fn quote(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
}

// str returns the source text of the expression.
pub fn (re &Regexp) str() string {
	return re.expr
}

enum InstOp {
	rune_class
	any
	any_not_nl
	empty
	split
	jump
	match
	fail
}

// Empty-width conditions.
const empty_begin_line = 1
const empty_end_line = 2
const empty_begin_text = 4
const empty_end_text = 8
const empty_word_boundary = 16
const empty_no_word_boundary = 32

struct Inst {
mut:
	op    InstOp
	class []rune
	// fold makes a one-rune instruction match the rune's case orbit.
	fold bool
	cond int
	x    int
	y    int
}

// A Frag is a piece of program: where it starts and the holes to fill
// with what comes next.
struct Frag {
	start int
	out   []Hole
	// nullable reports that the piece can match nothing.
	nullable bool
}

struct Hole {
	pc  int
	alt bool
}

struct Compiler {
mut:
	insts []Inst
}

fn (mut c Compiler) emit(i Inst) int {
	c.insts << i
	return c.insts.len - 1
}

fn (mut c Compiler) patch(holes []Hole, target int) {
	for h in holes {
		if h.alt {
			c.insts[h.pc].y = target
		} else {
			c.insts[h.pc].x = target
		}
	}
}

fn (mut c Compiler) compile(n &Node) Frag {
	match n.op {
		.no_match {
			pc := c.emit(Inst{
				op: .fail
			})
			return Frag{
				start: pc
			}
		}
		.empty_match {
			return c.empty(0)
		}
		.literal {
			mut f := Frag{}
			for i, r in n.runes {
				g := c.rune_inst([r], n.flags)
				f = if i == 0 { g } else { c.cat(f, g) }
			}
			return f
		}
		.char_class {
			return c.rune_inst(n.runes, n.flags)
		}
		.any_char_not_nl {
			pc := c.emit(Inst{
				op: .any_not_nl
			})
			return Frag{
				start: pc
				out:   [Hole{pc, false}]
			}
		}
		.any_char {
			pc := c.emit(Inst{
				op: .any
			})
			return Frag{
				start: pc
				out:   [Hole{pc, false}]
			}
		}
		.begin_line {
			return c.empty(empty_begin_line)
		}
		.end_line {
			return c.empty(empty_end_line)
		}
		.begin_text {
			return c.empty(empty_begin_text)
		}
		.end_text {
			return c.empty(empty_end_text)
		}
		.word_boundary {
			return c.empty(empty_word_boundary)
		}
		.no_word_boundary {
			return c.empty(empty_no_word_boundary)
		}
		.capture {
			return c.compile(n.subs[0])
		}
		.star {
			return c.star(c.compile(n.subs[0]))
		}
		.plus {
			return c.plus(c.compile(n.subs[0]))
		}
		.quest {
			return c.quest(c.compile(n.subs[0]))
		}
		.repeat {
			return c.repeat(n.subs[0], n.min, n.max)
		}
		.concat {
			mut f := c.compile(n.subs[0])
			for sub in n.subs[1..] {
				f = c.cat(f, c.compile(sub))
			}
			return f
		}
		.alternate {
			mut f := c.compile(n.subs[0])
			for sub in n.subs[1..] {
				f = c.alt(f, c.compile(sub))
			}
			return f
		}
		else {
			return c.empty(0)
		}
	}
}

fn (mut c Compiler) empty(cond int) Frag {
	pc := c.emit(Inst{
		op:   .empty
		cond: cond
	})
	return Frag{
		start:    pc
		out:      [Hole{pc, false}]
		nullable: true
	}
}

// rune_inst matches one rune against a class, or against one rune and,
// with fold_case, its case orbit, as Go's compiler does.
fn (mut c Compiler) rune_inst(class []rune, flags u16) Frag {
	fold := flags & fold_case != 0 && class.len == 1 && simple_fold(class[0]) != class[0]
	pc := c.emit(Inst{
		op:    .rune_class
		class: class
		fold:  fold
	})
	return Frag{
		start: pc
		out:   [Hole{pc, false}]
	}
}

fn (mut c Compiler) cat(a Frag, b Frag) Frag {
	c.patch(a.out, b.start)
	return Frag{
		start:    a.start
		out:      b.out
		nullable: a.nullable && b.nullable
	}
}

fn (mut c Compiler) alt(a Frag, b Frag) Frag {
	pc := c.emit(Inst{
		op: .split
		x:  a.start
		y:  b.start
	})
	mut out := a.out.clone()
	out << b.out
	return Frag{
		start:    pc
		out:      out
		nullable: a.nullable || b.nullable
	}
}

fn (mut c Compiler) quest(a Frag) Frag {
	pc := c.emit(Inst{
		op: .split
		x:  a.start
	})
	mut out := a.out.clone()
	out << Hole{pc, true}
	return Frag{
		start:    pc
		out:      out
		nullable: true
	}
}

fn (mut c Compiler) star(a Frag) Frag {
	pc := c.emit(Inst{
		op: .split
		x:  a.start
	})
	c.patch(a.out, pc)
	return Frag{
		start:    pc
		out:      [Hole{pc, true}]
		nullable: true
	}
}

fn (mut c Compiler) plus(a Frag) Frag {
	pc := c.emit(Inst{
		op: .split
		x:  a.start
	})
	c.patch(a.out, pc)
	return Frag{
		start:    a.start
		out:      [Hole{pc, true}]
		nullable: a.nullable
	}
}

// repeat writes x{min,max} out: min copies, then max - min optional ones,
// or a star for x{min,}.
fn (mut c Compiler) repeat(sub &Node, min int, max int) Frag {
	if max == -1 {
		if min == 0 {
			return c.star(c.compile(sub))
		}
		// x{n,} is n - 1 copies of x, then x+.
		mut f := Frag{}
		mut have := false
		for _ in 0 .. min - 1 {
			g := c.compile(sub)
			f = if have { c.cat(f, g) } else { g }
			have = true
		}
		last := c.plus(c.compile(sub))
		return if have { c.cat(f, last) } else { last }
	}
	if max == 0 {
		return c.empty(0)
	}
	mut f := Frag{}
	mut have := false
	for _ in 0 .. min {
		g := c.compile(sub)
		f = if have { c.cat(f, g) } else { g }
		have = true
	}
	if max > min {
		// The optional copies nest: (x(x(x)?)?)?.
		mut tail := c.quest(c.compile(sub))
		for _ in 0 .. max - min - 1 {
			g := c.compile(sub)
			tail = c.quest(c.cat(g, tail))
		}
		f = if have { c.cat(f, tail) } else { tail }
	}
	return f
}

// match_string reports whether s holds a match of the expression.
pub fn (re &Regexp) match_string(s string) bool {
	mut m := Machine{
		insts: re.insts
		mark:  []int{len: re.insts.len, init: -1}
	}
	return m.run(s, re.start)
}

struct Machine {
	insts []Inst
mut:
	mark []int
	gen  int
}

fn is_word(r i32) bool {
	return (r >= `0` && r <= `9`) || (r >= `A` && r <= `Z`) || (r >= `a` && r <= `z`) || r == `_`
}

// empty_flags returns the empty-width conditions that hold between prev
// and next, as Go's syntax.EmptyOpContext does; -1 stands for the edge of
// the text. (V's rune is unsigned, so positions use i32.)
fn empty_flags(prev i32, next i32) int {
	mut op := empty_no_word_boundary
	mut boundary := 0
	if is_word(prev) {
		boundary = 1
	} else if prev == `\n` {
		op |= empty_begin_line
	} else if prev < 0 {
		op |= empty_begin_text | empty_begin_line
	}
	if is_word(next) {
		boundary ^= 1
	} else if next == `\n` {
		op |= empty_end_line
	} else if next < 0 {
		op |= empty_end_text | empty_end_line
	}
	if boundary != 0 {
		op ^= empty_word_boundary | empty_no_word_boundary
	}
	return op
}

// match_rune is Go's Inst.MatchRunePos, reporting only whether r
// matches.
fn (inst &Inst) match_rune(r rune) bool {
	runes := inst.class
	if runes.len == 1 {
		r0 := runes[0]
		if r == r0 {
			return true
		}
		if inst.fold {
			mut r1 := simple_fold(r0)
			for r1 != r0 {
				if r == r1 {
					return true
				}
				r1 = simple_fold(r1)
			}
		}
		return false
	}
	// The first few pairs, then a binary search.
	for j := 0; j < runes.len && j <= 8; j += 2 {
		if r < runes[j] {
			return false
		}
		if r <= runes[j + 1] {
			return true
		}
	}
	mut lo := 0
	mut hi := runes.len / 2
	for lo < hi {
		m := lo + (hi - lo) / 2
		if runes[2 * m] <= r {
			if r <= runes[2 * m + 1] {
				return true
			}
			lo = m + 1
		} else {
			hi = m
		}
	}
	return false
}

// add follows the empty steps from pc and adds the threads that wait on a
// character; it reports reaching a match.
fn (mut m Machine) add(mut list []int, pc int, flags int) bool {
	mut stack := [pc]
	for stack.len > 0 {
		i := stack.pop()
		if m.mark[i] == m.gen {
			continue
		}
		m.mark[i] = m.gen
		inst := m.insts[i]
		match inst.op {
			.match {
				return true
			}
			.fail {}
			.jump {
				stack << inst.x
			}
			.split {
				stack << inst.y
				stack << inst.x
			}
			.empty {
				if inst.cond & ~flags == 0 {
					stack << inst.x
				}
			}
			else {
				list << i
			}
		}
	}
	return false
}

fn (mut m Machine) run(s string, start int) bool {
	runes := runes_of(s)
	mut clist := []int{}
	mut nlist := []int{}
	mut prev := i32(-1)
	for pos := 0; pos <= runes.len; pos++ {
		next := if pos < runes.len { i32(runes[pos]) } else { i32(-1) }
		flags := empty_flags(prev, next)
		m.gen++
		// The threads that stepped over the last character come first,
		// then a fresh start: the match may begin anywhere.
		mut seeded := []int{cap: nlist.len + 1}
		for pc in nlist {
			if m.add(mut seeded, pc, flags) {
				return true
			}
		}
		if m.add(mut seeded, start, flags) {
			return true
		}
		clist = seeded.clone()
		if pos == runes.len {
			break
		}
		nlist = []int{}
		for pc in clist {
			inst := m.insts[pc]
			ok := match inst.op {
				.rune_class { inst.match_rune(rune(next)) }
				.any { true }
				.any_not_nl { next != `\n` }
				else { false }
			}
			if ok {
				nlist << inst.x
			}
		}
		prev = next
	}
	return false
}
