module str

// A small regular expression engine for the inflection rules, which are
// written as the pluralize library writes them. It reads what those rules
// use: literals, classes such as [^aeiou] with ranges and \w, groups with
// alternatives, (?:...) groups that capture nothing, the ? quantifier,
// and the ^, $ and \b anchors. A pattern matches without regard to case.

enum NodeKind {
	literal
	class
	group
	begin
	end
	boundary
	close
}

struct Node {
mut:
	kind     NodeKind
	ch       rune
	negated  bool
	singles  []rune
	ranges   [][]rune
	word     bool // the class holds \w
	options  [][]Node
	capture  int // a group's number, and 0 for one that captures nothing
	optional bool
}

// Step is one piece of a compiled pattern. next is the step that follows
// it, and -1 where the pattern ends.
struct Step {
mut:
	kind     NodeKind
	ch       rune
	negated  bool
	singles  []rune
	ranges   [][]rune
	word     bool
	heads    []int // the first step of each of a group's alternatives
	capture  int
	optional bool
	next     int
}

struct Pattern {
mut:
	steps  []Step
	first  int
	groups int
}

struct Reader {
	text []rune
mut:
	at     int
	groups int
}

fn compile(source string) Pattern {
	mut r := Reader{
		text: source.runes()
	}
	options := r.alternatives()
	nodes := if options.len == 1 {
		options[0]
	} else {
		[Node{
			kind:    .group
			options: options
		}]
	}
	mut p := Pattern{
		groups: r.groups
	}
	p.first = p.link(nodes, -1)
	return p
}

// link lays a sequence of nodes out as steps that lead to `next`, and
// returns the first of them.
fn (mut p Pattern) link(nodes []Node, next int) int {
	mut following := next
	for i := nodes.len - 1; i >= 0; i-- {
		node := nodes[i]
		at := p.steps.len
		p.steps << Step{
			kind:     node.kind
			ch:       node.ch
			negated:  node.negated
			singles:  node.singles
			ranges:   node.ranges
			word:     node.word
			capture:  node.capture
			optional: node.optional
			next:     following
		}
		if node.kind == .group {
			// Each alternative ends by closing the group, and goes on
			// to what follows it.
			mut heads := []int{}
			for option in node.options {
				closing := p.steps.len
				p.steps << Step{
					kind:    .close
					capture: node.capture
					next:    following
				}
				heads << p.link(option, closing)
			}
			p.steps[at].heads = heads
		}
		following = at
	}
	return following
}

// alternatives reads sequences separated by |, to the end of a group.
fn (mut r Reader) alternatives() [][]Node {
	mut options := [][]Node{}
	mut current := []Node{}
	for r.at < r.text.len {
		c := r.text[r.at]
		if c == `)` {
			break
		}
		r.at++
		if c == `|` {
			options << current
			current = []Node{}
			continue
		}
		mut node := Node{}
		if c == `(` {
			mut capture := 0
			if r.at + 1 < r.text.len && r.text[r.at] == `?` && r.text[r.at + 1] == `:` {
				r.at += 2
			} else {
				r.groups++
				capture = r.groups
			}
			inner := r.alternatives()
			r.at++ // the closing parenthesis
			node = Node{
				kind:    .group
				options: inner
				capture: capture
			}
		} else if c == `[` {
			node = r.class()
		} else if c == `^` {
			node = Node{
				kind: .begin
			}
		} else if c == `$` {
			node = Node{
				kind: .end
			}
		} else if c == `\\` {
			next := r.text[r.at]
			r.at++
			if next == `b` {
				node = Node{
					kind: .boundary
				}
			} else if next == `w` {
				node = Node{
					kind: .class
					word: true
				}
			} else {
				node = Node{
					kind: .literal
					ch:   next.to_lower()
				}
			}
		} else {
			node = Node{
				kind: .literal
				ch:   c.to_lower()
			}
		}
		if r.at < r.text.len && r.text[r.at] == `?` {
			r.at++
			node.optional = true
		}
		current << node
	}
	options << current
	return options
}

fn (mut r Reader) class() Node {
	mut node := Node{
		kind: .class
	}
	if r.text[r.at] == `^` {
		node.negated = true
		r.at++
	}
	for r.text[r.at] != `]` {
		mut c := r.text[r.at]
		r.at++
		if c == `\\` {
			c = r.text[r.at]
			r.at++
			if c == `w` {
				node.word = true
				continue
			}
			if c == `u` {
				c = r.code_point()
			}
		}
		if r.text[r.at] == `-` && r.text[r.at + 1] != `]` {
			r.at++
			mut last := r.text[r.at]
			r.at++
			if last == `\\` && r.text[r.at] == `u` {
				r.at++
				last = r.code_point()
			}
			node.ranges << [c, last]
			continue
		}
		node.singles << c.to_lower()
	}
	r.at++
	return node
}

// code_point reads the four hexadecimal digits of a \u escape.
fn (mut r Reader) code_point() rune {
	digits := r.text[r.at..r.at + 4].string()
	r.at += 4
	return rune(digits.parse_uint(16, 32) or { 0 })
}

fn is_word(c rune) bool {
	return (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`) || c == `_`
}

fn (n &Step) holds(c rune) bool {
	small := c.to_lower()
	mut found := small in n.singles || (n.word && is_word(c))
	if !found {
		for pair in n.ranges {
			if (c >= pair[0] && c <= pair[1]) || (small >= pair[0] && small <= pair[1]) {
				found = true
				break
			}
		}
	}
	return found != n.negated
}

struct Found {
mut:
	start  int
	end    int
	starts []int
	ends   []int
	opened []int // where each group that is being matched began
}

// search finds the leftmost match in text.
fn (p &Pattern) search(text []rune) ?Found {
	mut found := Found{
		starts: []int{len: p.groups + 1, init: -1}
		ends:   []int{len: p.groups + 1, init: -1}
		opened: []int{len: p.groups + 1, init: -1}
	}
	for start in 0 .. text.len + 1 {
		end := p.run(p.first, text, start, mut found)
		if end >= 0 {
			found.start = start
			found.end = end
			return found
		}
	}
	return none
}

// run matches from a step at a position, and returns where the match
// ends, or -1. It tries a group's alternatives in order and an optional
// piece before its absence, as a backtracking engine does, and it leaves
// the groups as they were when it fails.
fn (p &Pattern) run(at int, text []rune, pos int, mut found Found) int {
	if at < 0 {
		return pos
	}
	step := &p.steps[at]
	mut end := -1
	match step.kind {
		.literal {
			if pos < text.len && text[pos].to_lower() == step.ch {
				end = p.run(step.next, text, pos + 1, mut found)
			}
		}
		.class {
			if pos < text.len && step.holds(text[pos]) {
				end = p.run(step.next, text, pos + 1, mut found)
			}
		}
		.begin {
			if pos == 0 {
				end = p.run(step.next, text, pos, mut found)
			}
		}
		.end {
			if pos == text.len {
				end = p.run(step.next, text, pos, mut found)
			}
		}
		.boundary {
			before := pos > 0 && is_word(text[pos - 1])
			after := pos < text.len && is_word(text[pos])
			if before != after {
				end = p.run(step.next, text, pos, mut found)
			}
		}
		.close {
			if step.capture == 0 {
				return p.run(step.next, text, pos, mut found)
			}
			old_start := found.starts[step.capture]
			old_end := found.ends[step.capture]
			found.starts[step.capture] = found.opened[step.capture]
			found.ends[step.capture] = pos
			end = p.run(step.next, text, pos, mut found)
			if end < 0 {
				found.starts[step.capture] = old_start
				found.ends[step.capture] = old_end
			}
			return end
		}
		.group {
			old := found.opened[step.capture]
			for head in step.heads {
				found.opened[step.capture] = pos
				end = p.run(head, text, pos, mut found)
				if end >= 0 {
					break
				}
			}
			if end < 0 {
				found.opened[step.capture] = old
			}
		}
	}
	if end < 0 && step.optional {
		return p.run(step.next, text, pos, mut found)
	}
	return end
}
