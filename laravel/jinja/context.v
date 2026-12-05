module jinja

// The variables of a running template, as MiniJinja's vm::context.

struct Frame {
mut:
	locals       map[string]Value
	ctx          Value
	current_loop ?&LoopState
	closure      ?&ClosureObject
}

fn new_frame(ctx Value) Frame {
	return Frame{
		ctx: ctx
	}
}

fn (f &Frame) sorted_local_keys() []string {
	mut keys := f.locals.keys()
	keys.sort()
	return keys
}

// Stack is the value stack of the VM.
struct Stack {
mut:
	values []Value
}

fn (mut s Stack) push(v Value) {
	s.values << v
}

fn (mut s Stack) pop() Value {
	return s.values.pop()
}

fn (mut s Stack) try_pop() ?Value {
	if s.values.len == 0 {
		return none
	}
	return s.values.pop()
}

fn (s &Stack) peek() Value {
	return s.values.last()
}

fn (mut s Stack) reverse_top(n int) {
	start := s.values.len - n
	mut i := start
	mut j := s.values.len - 1
	for i < j {
		s.values[i], s.values[j] = s.values[j], s.values[i]
		i++
		j--
	}
}

// get_call_args returns the top n values; with an unknown count, the
// count is popped first.
fn (mut s Stack) get_call_args(instr Instr) []Value {
	n := if instr.has_count { instr.n } else { s.pop().as_usize() or { 0 } }
	return s.values[s.values.len - n..].clone()
}

fn (mut s Stack) drop_top(n int) {
	s.values.trim(s.values.len - n)
}

struct Context {
mut:
	env               &Environment
	stack             []Frame
	outer_stack_depth int
	recursion_limit   int
}

fn new_context(env &Environment) Context {
	return Context{
		env:             env
		recursion_limit: env.recursion_limit
	}
}

fn new_context_with_frame(env &Environment, frame Frame) Context {
	mut c := new_context(env)
	c.stack << frame
	return c
}

fn (mut c Context) store(key string, value Value) {
	idx := c.stack.len - 1
	if mut closure := c.stack[idx].closure {
		closure.store(key, value)
	}
	c.stack[idx].locals[key] = value
}

fn (mut c Context) enclose(key string) {
	idx := c.stack.len - 1
	mut closure := c.stack[idx].closure or { return }
	if !closure.contains(key) {
		closure.store(key, c.load(key) or { undefined })
	}
}

fn (c &Context) closure() ?&ClosureObject {
	return c.stack.last().closure
}

fn (mut c Context) take_closure() ?&ClosureObject {
	idx := c.stack.len - 1
	rv := c.stack[idx].closure
	c.stack[idx].closure = none
	return rv
}

fn (mut c Context) reset_closure(closure ?&ClosureObject) {
	c.stack[c.stack.len - 1].closure = closure
}

fn (c &Context) clone_base() Value {
	if c.stack.len == 0 {
		return undefined
	}
	return c.stack[0].ctx
}

// load looks a variable up, from the innermost frame out: its locals, the
// loop variable, its context, and then the globals.
fn (c &Context) load(key string) ?Value {
	for i := c.stack.len - 1; i >= 0; i-- {
		frame := c.stack[i]
		if v := frame.locals[key] {
			return v
		}
		if l := frame.current_loop {
			if l.with_loop_var && key == 'loop' {
				return from_object(l.object)
			}
		}
		if rv := frame.ctx.get_attr_fast(key) {
			return rv
		}
	}
	return c.env.get_global(key)
}

// known_variables lists the variables a template can see.
fn (c &Context) known_variables(with_globals bool) []string {
	mut seen := map[string]bool{}
	mut out := []string{}
	for i := c.stack.len - 1; i >= 0; i-- {
		frame := c.stack[i]
		for key, _ in frame.locals {
			if key !in seen {
				seen[key] = true
				out << key
			}
		}
		if l := frame.current_loop {
			if l.with_loop_var && 'loop' !in seen {
				seen['loop'] = true
				out << 'loop'
			}
		}
		if mut it := frame.ctx.try_iter() {
			for {
				key := it.next() or { break }
				if s := key.as_str() {
					if s !in seen {
						frame.ctx.get_item(key) or { continue }
						seen[s] = true
						out << s
					}
				}
			}
		} else {
		}
	}
	if with_globals {
		for name, _ in c.env.globals {
			if name !in seen {
				seen[name] = true
				out << name
			}
		}
	}
	return out
}

fn (mut c Context) push_frame(f Frame) ! {
	c.check_depth()!
	c.stack << f
}

fn (mut c Context) pop_frame() Frame {
	return c.stack.pop()
}

fn (c &Context) exports() map[string]Value {
	return c.stack[0].locals
}

fn (mut c Context) current_loop() ?&LoopState {
	for i := c.stack.len - 1; i >= 0; i-- {
		if l := c.stack[i].current_loop {
			return l
		}
	}
	return none
}

fn (mut c Context) next_loop_item() ?Value {
	for i := c.stack.len - 1; i >= 0; i-- {
		if mut l := c.stack[i].current_loop {
			item := l.next()
			if item != none {
				c.stack[i].locals = map[string]Value{}
			}
			return item
		}
	}
	return none
}

fn (c &Context) depth() int {
	return c.outer_stack_depth + c.stack.len
}

fn (mut c Context) incr_depth(delta int) ! {
	c.outer_stack_depth += delta
	c.check_depth()!
}

fn (mut c Context) decr_depth(delta int) {
	c.outer_stack_depth -= delta
}

fn (c &Context) check_depth() ! {
	if c.depth() > c.recursion_limit {
		return new_error(.invalid_operation, 'recursion limit exceeded')
	}
}
