module inertia

import context
import laravel.date
import laravel.jinja
import laravel.jsontext
import laravel.pagination
import laravel.web

// The headers that Inertia's client sends.
const header_inertia = 'X-Inertia'
const header_version = 'X-Inertia-Version'
const header_partial_component = 'X-Inertia-Partial-Component'
const header_partial_data = 'X-Inertia-Partial-Data'
const header_partial_except = 'X-Inertia-Partial-Except'
const header_reset = 'X-Inertia-Reset'
const header_error_bag = 'X-Inertia-Error-Bag'
const header_except_once = 'X-Inertia-Except-Once-Props'
const header_scroll_intent = 'X-Inertia-Infinite-Scroll-Merge-Intent'
const header_location = 'X-Inertia-Location'
const header_redirect = 'X-Inertia-Redirect'

// Metadata is what the page object says about its props.
struct Metadata {
mut:
	shared_props     []string
	merge_props      []string
	prepend_props    []string
	deep_merge_props []string
	match_props_on   []string
	deferred_props   map[string][]string
	rescued_props    []string
	once_props       map[string]OnceProp
	scroll_props     map[string]ScrollProp
	live_props       map[string]LiveProp
}

// LiveProp is the broadcast events that make the client reload a prop.
struct LiveProp {
	listeners []LiveListener
	throttle  ?i64
}

// ScrollProp is where an infinite scroll prop's page sits among its pages.
struct ScrollProp {
	page_name     string
	previous_page jinja.Value
	next_page     jinja.Value
	current_page  jinja.Value
	reset         bool
}

struct OnceProp {
	prop       string
	expires_at ?i64
}

// Resolver turns a page's props into the values the client receives, as
// the request's partial reload headers ask.
struct Resolver {
mut:
	r       &web.Request = unsafe { nil }
	reload  ?Reload
	inertia bool
	reset   []string
	loaded  []string
	meta    Metadata
}

// Reload is what a partial reload of the page asks for. No only asks for
// every prop.
struct Reload {
	only   []string
	except []string
}

fn new_resolver(r &web.Request, component string) Resolver {
	mut rs := Resolver{
		r:       r
		inertia: r.header_value(header_inertia) != ''
		reset:   list(r.header_value(header_reset))
		loaded:  list(r.header_value(header_except_once))
	}
	if r.header_value(header_partial_component) == component {
		rs.reload = Reload{
			only:   list(r.header_value(header_partial_data))
			except: list(r.header_value(header_partial_except))
		}
	}
	return rs
}

fn list(header string) []string {
	mut items := []string{}
	for item in header.split(',') {
		trimmed := item.trim_space()
		if trimmed != '' {
			items << trimmed
		}
	}
	return items
}

// resolve returns the page's props, the shared props first so the page's
// own replace them. Keys merge before their dots unpack, so a page's
// auth.can joins a shared auth.user.
fn (mut rs Resolver) resolve(ctx context.Context, shared Props, page Props) !jinja.Value {
	for key, _ in shared {
		name := key.all_before('.')
		if name !in rs.meta.shared_props {
			rs.meta.shared_props << name
		}
	}
	rs.meta.shared_props.sort()

	mut all := shared.clone()
	for key, v in page {
		all[key] = v
	}
	return rs.props(ctx, unpack(all), '', false)!
}

fn (mut rs Resolver) props(ctx context.Context, props Props, prefix string, parent_resolved bool) !jinja.Value {
	mut keys := props.keys()
	jsontext.sort_keys(mut keys)
	mut result := jinja.new_value_map()
	for key in keys {
		path := if prefix != '' { prefix + '.' + key } else { key }
		raw := props[key] or { continue }
		prop := as_prop(raw)
		prop.check_live(path)!
		if reload := rs.reload {
			if prop.load != .always && !parent_resolved && !reload.wants(path) {
				continue
			}
		}
		resolved, ok := rs.prop(ctx, prop, path, parent_resolved)!
		if !ok {
			continue
		}
		if resolved is Props {
			// A reload takes a Func's map whole.
			was_map := raw is Props
			result.insert(jinja.from_str(key), rs.props(ctx, resolved, path, parent_resolved
				|| !was_map)!)
			continue
		}
		result.insert(jinja.from_str(key), to_json_value(resolved)!)
	}
	return jinja.from_map(result)
}

// prop returns the prop's value, running its Func, and reports false when
// the page leaves it out.
fn (mut rs Resolver) prop(ctx context.Context, prop Prop, path string, parent_resolved bool) !(Value, bool) {
	if rs.reload == none && rs.skips_full_visit(prop, path) {
		return nothing, false
	}
	inner := prop.inner()
	mut v := inner
	if inner is Func {
		f := inner
		v = f(ctx) or {
			if !prop.rescue {
				return err
			}
			web.report(ctx, err)
			rs.meta.rescued_props << path
			return nothing, false
		}
	}
	// A Func may return a Prop, which then takes part as one.
	if v is Prop {
		v.check_live(path)!
		return rs.prop(ctx, v, path, parent_resolved)
	}
	if prop.scroll {
		if v is ScrollPage {
			m := v.metadata
			rs.meta.scroll_props[path] = ScrollProp{
				page_name:     m.page_name
				previous_page: page_ref(m.previous_page)
				next_page:     page_ref(m.next_page)
				current_page:  page_ref(m.current_page)
				reset:         path in rs.reset
			}
			v = Value(Json{
				value: v.page
			})
		} else {
			return error("inertia: the scroll prop ${path} is a ${kind_of(v)}, which isn't a page of items: pass a paginator through inertia.value, such as a query's cursor_paginate returns")
		}
	}
	rs.collect(prop, path)
	rs.collect_live(prop, path, parent_resolved)
	return v, true
}

fn page_ref(ref ?pagination.PageRef) jinja.Value {
	if r := ref {
		return match r {
			int { jinja.from_int(r) }
			string { jinja.from_str(r) }
		}
	}
	return jinja.none_value
}

fn kind_of(v Value) string {
	return match v {
		Json { v.value.kind().str() }
		Func { 'function' }
		Prop { 'prop' }
		Props { 'map of props' }
		ScrollPage { 'page' }
		[]Value, []int, []string { 'list' }
		bool { 'bool' }
		f64, i64, int, u64 { 'number' }
		string { 'string' }
	}
}

// as_prop returns a value as a Prop. A plain value loads with the page and
// has no other behaviors.
fn as_prop(v Value) Prop {
	if v is Prop {
		return v
	}
	return new_prop(v)
}

// skips_full_visit reports whether a full visit leaves the prop out, and
// records what the client needs to know about it.
fn (mut rs Resolver) skips_full_visit(prop Prop, path string) bool {
	if prop.load == .optional || prop.load == .deferred {
		if prop.load == .deferred && !rs.already_loaded(prop, path) {
			mut group := rs.meta.deferred_props[prop.group] or { []string{} }
			group << path
			rs.meta.deferred_props[prop.group] = group
		}
		rs.collect(prop, path)
		rs.collect_live(prop, path, false)
		return true
	}
	if rs.inertia && rs.already_loaded(prop, path) {
		rs.collect_once(prop, path)
		rs.collect_live(prop, path, false)
		return true
	}
	return false
}

fn (rs &Resolver) already_loaded(prop Prop, path string) bool {
	key := if prop.once_key != '' { prop.once_key } else { path }
	return prop.once && !prop.fresh && key in rs.loaded
}

// collect records how the client merges and keeps the prop. A partial
// reload describes only the props it asks for.
fn (mut rs Resolver) collect(prop Prop, path string) {
	if reload := rs.reload {
		if !reload.asks_for(path) {
			return
		}
	}
	if (prop.merging != .no_merge || prop.scroll) && path !in rs.reset {
		items := if prop.wrapped_in != '' { prop.wrapped_in } else { 'data' }
		if prop.scroll && rs.r.header_value(header_scroll_intent) == 'prepend' {
			rs.meta.prepend_props << path + '.' + items
		} else if prop.scroll {
			rs.meta.merge_props << path + '.' + items
		} else if prop.merging == .deep_merge {
			rs.meta.deep_merge_props << path
		} else if prop.appends_at.len > 0 || prop.prepends_at.len > 0 {
			for at in prop.appends_at {
				rs.meta.merge_props << path + '.' + at
			}
			for at in prop.prepends_at {
				rs.meta.prepend_props << path + '.' + at
			}
		} else if prop.merging == .append_items {
			rs.meta.merge_props << path
		} else if prop.merging == .prepend_items {
			rs.meta.prepend_props << path
		}
		for field in prop.matches_on {
			rs.meta.match_props_on << path + '.' + field
		}
	}
	rs.collect_once(prop, path)
}

// collect_live records a live prop's listeners. A partial reload
// describes the props it asks for, and also those it sends without
// asking, as always props and the props inside a resolved one are, whose
// listeners may have changed with their values.
fn (mut rs Resolver) collect_live(prop Prop, path string, parent_resolved bool) {
	if !prop.is_live {
		return
	}
	if reload := rs.reload {
		if prop.load != .always && !parent_resolved && !reload.asks_for(path) {
			return
		}
	}
	rs.meta.live_props[path] = LiveProp{
		listeners: prop.live
		throttle:  prop.throttle
	}
}

fn (mut rs Resolver) collect_once(prop Prop, path string) {
	if !prop.once {
		return
	}
	mut expires_at := ?i64(none)
	if prop.has_ttl {
		at := date.now(rs.r).add(prop.ttl)
		expires_at = at.unix_milli()
	} else if t := prop.expires {
		expires_at = t.unix_milli()
	}
	key := if prop.once_key != '' { prop.once_key } else { path }
	rs.meta.once_props[key] = OnceProp{
		prop:       path
		expires_at: expires_at
	}
}

// wants reports whether the reload asks for the prop at path or for a prop
// inside it.
fn (p Reload) wants(path string) bool {
	leads := p.only.any(it.starts_with(path + '.'))
	return (p.only.len == 0 || within(path, p.only) || leads) && !within(path, p.except)
}

// asks_for reports whether the reload asks for the prop at path, or for a
// prop it is inside.
fn (p Reload) asks_for(path string) bool {
	return (p.only.len == 0 || within(path, p.only)) && !within(path, p.except)
}

// within reports whether path is one of the paths or inside one.
fn within(path string, paths []string) bool {
	return paths.any(path == it || path.starts_with(it + '.'))
}

// unpack returns props with each dotted key, such as auth.user, set as a
// nested prop.
fn unpack(props Props) Props {
	mut keys := props.keys()
	jsontext.sort_keys(mut keys)
	mut result := Props{}
	for key in keys {
		if !key.contains('.') {
			result[key] = props[key] or { nothing }
		}
	}
	for key in keys {
		if key.contains('.') {
			set(mut result, key.split('.'), props[key] or { nothing })
		}
	}
	return result
}

// set sets v at the path of segments inside node. It copies the Props on
// the path, so the props a handler passed stay as they were. A Func or Prop
// on the path keeps its behavior: the value joins its result.
fn set(mut node Props, segments []string, v Value) {
	key := segments[0]
	if segments.len == 1 {
		node[key] = v
		return
	}
	node[key] = merge_into(node[key] or { nothing }, segments[1..], v)
}

fn merge_into(target Value, segments []string, v Value) Value {
	if target is Prop {
		return Prop{
			...target
			value: [merge_into(target.inner(), segments, v)]
		}
	}
	if target is Func {
		f := target
		rest := segments.clone()
		return Func(fn [f, rest, v] (ctx context.Context) !Value {
			resolved := f(ctx)!
			return merge_into(resolved, rest, v)
		})
	}
	mut nested := branch(target)
	set(mut nested, segments, v)
	return Value(nested)
}

// branch returns a copy of a value to set nested props in when it is a
// map, and an empty map when it isn't.
fn branch(v Value) Props {
	if v is Props {
		return v.clone()
	}
	if v is Json {
		m := v.value
		if m.kind() == .map {
			mut copy := Props{}
			mut it := m.try_iter() or { return copy }
			for {
				key := it.next() or { break }
				copy[key.as_str() or { key.str() }] = Value(Json{
					value: m.get_item(key) or { jinja.none_value }
				})
			}
			return copy
		}
	}
	return Props{}
}

// to_json_value converts a resolved value, which holds no Func or Prop,
// into the value the page's JSON writes.
fn to_json_value(v Value) !jinja.Value {
	return match v {
		Json {
			v.value
		}
		string {
			jinja.from_str(v)
		}
		int {
			jinja.from_int(v)
		}
		i64 {
			jinja.from_i64(v)
		}
		u64 {
			jinja.from_u64(v)
		}
		f64 {
			jinja.from_f64(v)
		}
		bool {
			jinja.from_bool(v)
		}
		[]string {
			jinja.from_seq(v.map(jinja.from_str(it)))
		}
		[]int {
			jinja.from_seq(v.map(jinja.from_int(it)))
		}
		[]Value {
			mut items := []jinja.Value{cap: v.len}
			for item in v {
				items << to_json_value(item)!
			}
			jinja.from_seq(items)
		}
		Props {
			props_json(v)!
		}
		ScrollPage {
			v.page
		}
		Func {
			return error('inertia: a prop holds a function inside a list, which can\'t run there')
		}
		Prop {
			return error('inertia: a prop holds a Prop inside a list, which only takes part at the top of a prop')
		}
	}
}

fn props_json(p Props) !jinja.Value {
	mut keys := p.keys()
	jsontext.sort_keys(mut keys)
	mut m := jinja.new_value_map()
	for key in keys {
		m.insert(jinja.from_str(key), to_json_value(p[key] or { nothing })!)
	}
	return jinja.from_map(m)
}
