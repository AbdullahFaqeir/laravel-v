module jinja

// The objects the VM makes: loops, macros, closures, modules, namespaces
// and functions, as MiniJinja's.

struct RecursionJump {
	target  int
	capture bool
}

// LoopState is a loop's state on its frame.
@[heap]
struct LoopState {
mut:
	with_loop_var          bool
	current_recursion_jump ?RecursionJump
	object                 &LoopObject
}

fn new_loop_state(iter ValueIter, depth int, with_loop_var bool, recurse_jump_target ?int, current_recursion_jump ?RecursionJump) &LoopState {
	return &LoopState{
		with_loop_var:          with_loop_var
		current_recursion_jump: current_recursion_jump
		object:                 &LoopObject{
			idx:                 -1
			len:                 iter.size
			depth:               depth
			recurse_jump_target: recurse_jump_target
			iter:                iter
		}
	}
}

fn (l &LoopState) did_not_iterate() bool {
	return l.object.idx == 0
}

fn (mut l LoopState) next() ?Value {
	mut o := l.object
	o.idx++
	o.prev_item = o.current_item
	o.current_item = none
	if n := o.next_item {
		o.current_item = n
		o.next_item = none
	} else {
		o.current_item = o.iter.next()
	}
	return o.current_item
}

// LoopObject is the `loop` variable.
@[heap]
pub struct LoopObject {
	ObjectBase
mut:
	len                 ?int
	idx                 int
	depth               int
	last_changed_value  ?[]Value
	recurse_jump_target ?int
	iter                ValueIter
	prev_item           ?Value
	current_item        ?Value
	next_item           ?Value
	peeked              bool
}

pub fn (o &LoopObject) repr() ObjectRepr {
	return .map
}

pub fn (o &LoopObject) call(mut state State, args []Value) !Value {
	return new_error(.invalid_operation, 'loop recursion cannot be called this way')
}

pub fn (o &LoopObject) call_method(mut state State, name string, args []Value) !Value {
	mut m := unsafe { o }
	if name == 'changed' {
		changed := if last := o.last_changed_value {
			!values_list_equal(last, args)
		} else {
			true
		}
		if changed {
			m.last_changed_value = args.clone()
			return from_bool(true)
		}
		return from_bool(false)
	}
	if name == 'cycle' {
		if args.len == 0 {
			return undefined
		}
		return args[o.idx % args.len]
	}
	return error_of(.unknown_method)
}

fn values_list_equal(a []Value, b []Value) bool {
	if a.len != b.len {
		return false
	}
	for i in 0 .. a.len {
		if !values_equal(a[i], b[i]) {
			return false
		}
	}
	return true
}

pub fn (o &LoopObject) enumerate() Enumerator {
	return Enumerator{
		kind: .str
		strs: ['index0', 'index', 'length', 'revindex', 'revindex0', 'first', 'last', 'depth',
			'depth0', 'previtem', 'nextitem']
	}
}

pub fn (o &LoopObject) get_value(key Value) ?Value {
	k := key.as_str()?
	if o.idx < 0 {
		return undefined
	}
	idx := u64(o.idx)
	if k == 'index' {
		return from_u64(idx + 1)
	}
	return match k {
		'index0' {
			from_u64(idx)
		}
		'length' {
			if l := o.len { from_u64(u64(l)) } else { undefined }
		}
		'revindex' {
			if l := o.len { from_u64(sat_sub_u64(u64(l), idx)) } else { undefined }
		}
		'revindex0' {
			if l := o.len { from_u64(sat_sub_u64(sat_sub_u64(u64(l), idx), 1)) } else { undefined }
		}
		'first' {
			from_bool(idx == 0)
		}
		'last' {
			if l := o.len { from_bool(l == 0 || idx == u64(l) - 1) } else { from_bool(false) }
		}
		'depth' {
			from_u64(u64(o.depth + 1))
		}
		'depth0' {
			from_u64(u64(o.depth))
		}
		'previtem' {
			o.prev_item or { undefined }
		}
		'nextitem' {
			mut m := unsafe { o }
			if n := o.next_item {
				n
			} else {
				nv := m.iter.next()
				m.next_item = nv
				nv or { undefined }
			}
		}
		else {
			none
		}
	}
}

fn sat_sub_u64(a u64, b u64) u64 {
	return if a > b { a - b } else { 0 }
}

pub fn (o &LoopObject) render() ?string {
	len := if l := o.len { l.str() } else { '?' }
	idx := if o.idx < 0 { max_u64.str() } else { o.idx.str() }
	return '<loop ${idx}/${len}>'
}

pub fn (o &LoopObject) object_name() string {
	return 'Loop'
}

// MacroObject is a macro.
pub struct MacroObject {
	ObjectBase
	name             Value
	arg_spec         []Value
	macro_ref_id     int
	state_id         int
	closure          Value
	caller_reference bool
}

pub fn (o &MacroObject) enumerate() Enumerator {
	return Enumerator{
		kind: .str
		strs: ['name', 'arguments', 'caller']
	}
}

pub fn (o &MacroObject) get_value(key Value) ?Value {
	k := key.as_str()?
	return match k {
		'name' { o.name }
		'arguments' { from_seq(o.arg_spec) }
		'caller' { from_bool(o.caller_reference) }
		else { none }
	}
}

// MacroCall is a macro call's arguments, bound to the macro's parameters.
struct MacroCall {
	caller ?Value
	args   []Value
}

pub fn (o &MacroObject) call(mut state State, all_args []Value) !Value {
	// Binding runs in a frame of its own, so that its temporaries are off
	// the stack while the macro (which may call itself) runs.
	bound := o.bind_args(state, all_args)!
	return o.invoke(mut state, bound)
}

fn (o &MacroObject) invoke(mut state State, bound MacroCall) !Value {
	mut out := new_output()
	eval_macro(mut state, o.macro_ref_id, mut out, o.closure, bound.caller, bound.args)!
	rv := out.result()
	if state.auto_escape.kind != .none_ {
		return from_safe_string(rv)
	}
	return from_str(rv)
}

@[noinline]
fn (o &MacroObject) bind_args(state &State, all_args []Value) !MacroCall {
	if state.id != o.state_id {
		return new_error(.invalid_operation, 'cannot call this macro. template state went away.')
	}
	mut args := all_args.clone()
	mut kwargs := ?&Kwargs(none)
	if args.len > 0 {
		if kw := extract_kwargs(args.last()) {
			kwargs = kw
			args = args[..args.len - 1].clone()
		}
	}
	if args.len > o.arg_spec.len {
		return error_of(.too_many_arguments)
	}
	mut kwargs_used := map[string]bool{}
	mut arg_values := []Value{cap: o.arg_spec.len}
	for idx, spec in o.arg_spec {
		name := spec.as_str() or {
			arg_values << undefined
			continue
		}
		mut kwarg := ?Value(none)
		if mut kw := kwargs {
			kwarg = kw.m.get(from_str(name))
		}
		if idx < args.len {
			if _ := kwarg {
				return new_error(.too_many_arguments, 'duplicate argument `${name}`')
			}
			arg_values << args[idx]
		} else if k := kwarg {
			kwargs_used[name] = true
			arg_values << k
		} else {
			arg_values << undefined
		}
	}
	mut caller := ?Value(none)
	if o.caller_reference {
		kwargs_used['caller'] = true
		mut c := undefined
		if mut kw := kwargs {
			c = kw.m.get(from_str('caller')) or { undefined }
		}
		caller = c
	}
	if kw := kwargs {
		for key in kw.m.keys {
			if k := key.as_str() {
				if k !in kwargs_used {
					return new_error(.too_many_arguments, 'unknown keyword argument `${k}`')
				}
			}
		}
	}
	return MacroCall{
		caller: caller
		args:   arg_values
	}
}

pub fn (o &MacroObject) render() ?string {
	return '<macro ${o.name.display()}>'
}

pub fn (o &MacroObject) object_name() string {
	return 'Macro'
}

// ClosureObject keeps the variables a macro reads from around it.
@[heap]
pub struct ClosureObject {
	ObjectBase
mut:
	values map[string]Value
}

fn (mut c ClosureObject) store(key string, value Value) {
	c.values[key] = value
}

fn (c &ClosureObject) contains(key string) bool {
	return key in c.values
}

pub fn (c &ClosureObject) get_value(key Value) ?Value {
	k := key.as_str()?
	return c.values[k] or { return none }
}

pub fn (c &ClosureObject) enumerate() Enumerator {
	mut keys := c.values.keys()
	keys.sort()
	return enumerate_values(keys.map(from_str(it)))
}

pub fn (c &ClosureObject) object_name() string {
	return 'Closure'
}

// ModuleObject is an imported template: its exports, and its output when
// it's printed.
pub struct ModuleObject {
	ObjectBase
	values   ValueMap
	captured Value
}

pub fn (m &ModuleObject) get_value(key Value) ?Value {
	return m.values.get(key)
}

pub fn (m &ModuleObject) enumerate() Enumerator {
	return enumerate_values(m.values.keys)
}

pub fn (m &ModuleObject) render() ?string {
	return m.captured.display()
}

pub fn (m &ModuleObject) object_name() string {
	return 'Module'
}

// NamespaceObject is a namespace(), whose attributes templates can set.
@[heap]
pub struct NamespaceObject {
	ObjectBase
mut:
	data map[string]Value
}

pub fn (n &NamespaceObject) get_value(key Value) ?Value {
	k := key.as_str()?
	return n.data[k] or { return none }
}

pub fn (n &NamespaceObject) enumerate() Enumerator {
	mut keys := n.data.keys()
	keys.sort()
	return enumerate_values(keys.map(from_str(it)))
}

fn (mut n NamespaceObject) set_value(key string, value Value) {
	n.data[key] = value
}

pub fn (n &NamespaceObject) object_name() string {
	return 'Namespace'
}

// FunctionObject is a function a template can call: a filter, a test or a
// global.
pub struct FunctionObject {
	ObjectBase
	name string
	f    fn (mut state State, args []Value) !Value = unsafe { nil }
}

pub fn (f &FunctionObject) repr() ObjectRepr {
	return .plain
}

pub fn (f &FunctionObject) call(mut state State, args []Value) !Value {
	return f.f(mut state, args)
}

pub fn (f &FunctionObject) render() ?string {
	return f.name
}

pub fn (f &FunctionObject) object_name() string {
	return f.name
}

// from_function wraps a function as a value; name is how it prints.
pub fn from_function(name string, f fn (mut state State, args []Value) !Value) Value {
	return from_object(&FunctionObject{
		name: name
		f:    f
	})
}
