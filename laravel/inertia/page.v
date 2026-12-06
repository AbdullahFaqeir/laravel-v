module inertia

import net.http
import strings
import time
import laravel.foundation
import laravel.head
import laravel.jinja
import laravel.jsontext
import laravel.session
import laravel.vite
import laravel.web

// The session keys, as Inertia's Laravel adapter names them.
const flash_key = 'inertia.flash_data'
const clear_history_key = 'inertia.clear_history'
const preserve_fragment_key = 'inertia.preserve_fragment'

// PageObject is the page the client renders.
struct PageObject {
mut:
	component         string
	props             jinja.Value
	url               string
	version           string
	meta              Metadata
	preserve_big_ints bool
	clear_history     bool
	encrypt_history   bool
	preserve_fragment bool
	flash             ?jinja.Value
}

// render returns a response that renders a page component, such as
// "Users/Show" (resources/js/pages/Users/Show.tsx), with its props. Props
// given in several maps merge, a later one's winning.
//
// A full visit receives the root view holding the page, and an Inertia
// visit the page as JSON. The props resolve after the handler returns,
// and a partial reload runs only the Funcs the client asked for. On a
// route without the Middleware, the response fails with a 500.
pub fn render(component string, props ...Props) web.Response {
	mut merged := Props{}
	for p in props {
		for key, v in p {
			merged[key] = v
		}
	}
	return web.html('').then(fn [component, merged] (mut r web.Request, mut res web.Response) ! {
		render_into(mut r, mut res, component, merged)!
	})
}

// Page is a typed Inertia page, rendered with render_page: a struct whose
// fields are its props, named by `@[json: name]` when given, which may
// hold any value or a Prop, a Func or Props.
pub interface Page {
	component() string
}

// render_page returns an Inertia response for a typed page:
//
//	struct ShowPost {
//		post Post
//	}
//
//	fn (ShowPost) component() string { return 'Posts/Show' }
//
//	return inertia.render_page(ShowPost{post: post})
//
// The fields of an embedded struct are the page's own, a field marked
// `@[json: '-']` or `@[skip]` is left out, and so is one marked
// `@[omitempty]` that holds its zero value.
pub fn render_page[T](p T) web.Response {
	mut props := Props{}
	page_props(mut props, p)
	return render(p.component(), props)
}

fn page_props[T](mut props Props, p T) {
	$for field in T.fields {
		mut name := field.name
		mut skip := false
		mut omit := false
		for attr in field.attrs {
			if attr == 'skip' {
				skip = true
			} else if attr == 'omitempty' {
				omit = true
			} else if attr.starts_with('json:') {
				renamed := attr.all_after(':').trim_space().trim('\'"')
				if renamed == '-' {
					skip = true
				} else if renamed != '' {
					name = renamed
				}
			}
		}
		if !skip {
			$if field.is_embed {
				page_props(mut props, p.$(field.name))
			} $else {
				v := value(p.$(field.name))
				if !(omit && is_zero(v)) {
					props[name] = v
				}
			}
		}
	}
}

// is_zero reports whether a prop holds a zero value, which omitempty
// leaves out.
fn is_zero(v Value) bool {
	return match v {
		string { v == '' }
		bool { !v }
		int { v == 0 }
		i64 { v == 0 }
		u64 { v == 0 }
		f64 { v == 0 }
		[]string { v.len == 0 }
		[]int { v.len == 0 }
		[]Value { v.len == 0 }
		Props { v.len == 0 }
		Json { is_zero_json(v.value) }
		else { false }
	}
}

fn is_zero_json(v jinja.Value) bool {
	return match v.kind() {
		.none_, .undefined { true }
		.bool { !v.is_true() }
		.number { (v.as_i64() or { 1 }) == 0 && !v.is_true() }
		.string { (v.as_str() or { '' }) == '' }
		.seq, .map { (v.len() or { 0 }) == 0 }
		else { false }
	}
}

fn render_into(mut r web.Request, mut res web.Response, component string, props Props) ! {
	mut st := from(r, 'render')!
	guard_head('page', props)!
	p := st.page(mut r, component, props)!
	encoded := p.encode(st.big_ints) or {
		return error('inertia: encoding the props of ${component}: ${err.msg()}')
	}
	if r.header_value(header_inertia) != '' {
		res.body = encoded
		res.header.set_custom('Content-Type', 'application/json') or {}
		res.header.set_custom(header_inertia, 'true') or {}
		return
	}
	res.body = st.root_view(mut r, p, encoded)!
}

fn (st &State) page(mut r web.Request, component string, props Props) !PageObject {
	mut rs := new_resolver(r, component)
	resolved := rs.resolve(r, st.shared, props)!
	mut p := PageObject{
		component:         component
		props:             resolved
		url:               if r.raw_query != '' { r.raw_path + '?' + r.raw_query } else { r.raw_path }
		version:           st.version
		meta:              rs.meta
		preserve_big_ints: st.big_ints
		encrypt_history:   st.encrypt
	}
	if r.has_session() {
		mut s := r.session()
		if s.has(clear_history_key) {
			s.forget(clear_history_key)
			p.clear_history = true
		}
		if s.has(preserve_fragment_key) {
			s.forget(preserve_fragment_key)
			p.preserve_fragment = true
		}
		if flashed := session.value[map[string]string](mut s, flash_key) {
			if flashed.len > 0 {
				s.forget(flash_key)
				mut keys := flashed.keys()
				jsontext.sort_keys(mut keys)
				mut m := jinja.new_value_map()
				for key in keys {
					m.insert(jinja.from_str(key), jinja.from_json(flashed[key] or { 'null' })!)
				}
				p.flash = jinja.from_map(m)
			}
		}
	}
	return p
}

// encode writes the page as JSON with HTML escaped, so the root view can
// hold it in a script element.
fn (p PageObject) encode(big_ints bool) !string {
	opts := jinja.MarshalOptions{
		escape_html: true
	}
	mut out := strings.new_builder(256)
	out.write_string('{"component":')
	out.write_string(jinja.marshal(jinja.from_str(p.component), opts)!)
	out.write_string(',"props":')
	props := if big_ints { big_integers(p.props)! } else { p.props }
	out.write_string(jinja.marshal(props, opts)!)
	out.write_string(',"url":')
	out.write_string(jinja.marshal(jinja.from_str(p.url), opts)!)
	out.write_string(',"version":')
	out.write_string(jinja.marshal(jinja.from_str(p.version), opts)!)
	m := p.meta
	for name, items in {
		'sharedProps':    m.shared_props
		'mergeProps':     m.merge_props
		'prependProps':   m.prepend_props
		'deepMergeProps': m.deep_merge_props
		'matchPropsOn':   m.match_props_on
	} {
		if items.len > 0 {
			out.write_string(',"${name}":')
			out.write_string(jinja.marshal(strings_value(items), opts)!)
		}
	}
	if m.deferred_props.len > 0 {
		mut groups := m.deferred_props.keys()
		jsontext.sort_keys(mut groups)
		mut deferred := jinja.new_value_map()
		for group in groups {
			deferred.insert(jinja.from_str(group), strings_value(m.deferred_props[group] or { [] }))
		}
		out.write_string(',"deferredProps":')
		out.write_string(jinja.marshal(jinja.from_map(deferred), opts)!)
	}
	if m.rescued_props.len > 0 {
		out.write_string(',"rescuedProps":')
		out.write_string(jinja.marshal(strings_value(m.rescued_props), opts)!)
	}
	if m.once_props.len > 0 {
		mut keys := m.once_props.keys()
		jsontext.sort_keys(mut keys)
		mut once := jinja.new_value_map()
		for key in keys {
			prop := m.once_props[key] or { continue }
			mut entry := jinja.new_value_map()
			entry.insert(jinja.from_str('prop'), jinja.from_str(prop.prop))
			entry.insert(jinja.from_str('expiresAt'), if at := prop.expires_at {
				jinja.from_i64(at)
			} else {
				jinja.none_value
			})
			once.insert(jinja.from_str(key), jinja.from_map(entry))
		}
		out.write_string(',"onceProps":')
		out.write_string(jinja.marshal(jinja.from_map(once), opts)!)
	}
	if m.scroll_props.len > 0 {
		mut keys := m.scroll_props.keys()
		jsontext.sort_keys(mut keys)
		mut scrolls := jinja.new_value_map()
		for key in keys {
			s := m.scroll_props[key] or { continue }
			mut entry := jinja.new_value_map()
			entry.insert(jinja.from_str('pageName'), jinja.from_str(s.page_name))
			entry.insert(jinja.from_str('previousPage'), s.previous_page)
			entry.insert(jinja.from_str('nextPage'), s.next_page)
			entry.insert(jinja.from_str('currentPage'), s.current_page)
			entry.insert(jinja.from_str('reset'), jinja.from_bool(s.reset))
			scrolls.insert(jinja.from_str(key), jinja.from_map(entry))
		}
		out.write_string(',"scrollProps":')
		out.write_string(jinja.marshal(jinja.from_map(scrolls), opts)!)
	}
	if m.live_props.len > 0 {
		mut keys := m.live_props.keys()
		jsontext.sort_keys(mut keys)
		mut lives := jinja.new_value_map()
		for key in keys {
			l := m.live_props[key] or { continue }
			mut listeners := []jinja.Value{}
			for listener in l.listeners {
				mut channel := jinja.new_value_map()
				channel.insert(jinja.from_str('name'), jinja.from_str(listener.channel.name))
				channel.insert(jinja.from_str('type'), jinja.from_str(listener.channel.kind))
				mut entry := jinja.new_value_map()
				entry.insert(jinja.from_str('channel'), jinja.from_map(channel))
				entry.insert(jinja.from_str('events'), strings_value(listener.events))
				listeners << jinja.from_map(entry)
			}
			mut entry := jinja.new_value_map()
			entry.insert(jinja.from_str('listeners'), jinja.from_seq(listeners))
			if ms := l.throttle {
				entry.insert(jinja.from_str('throttle'), jinja.from_i64(ms))
			}
			lives.insert(jinja.from_str(key), jinja.from_map(entry))
		}
		out.write_string(',"liveProps":')
		out.write_string(jinja.marshal(jinja.from_map(lives), opts)!)
	}
	if p.preserve_big_ints {
		out.write_string(',"preserveBigIntegers":true')
	}
	if p.clear_history {
		out.write_string(',"clearHistory":true')
	}
	if p.encrypt_history {
		out.write_string(',"encryptHistory":true')
	}
	if p.preserve_fragment {
		out.write_string(',"preserveFragment":true')
	}
	if flash := p.flash {
		out.write_string(',"flash":')
		out.write_string(jinja.marshal(if big_ints { big_integers(flash)! } else { flash },
			opts)!)
	}
	out.write_u8(`}`)
	return out.str()
}

fn strings_value(items []string) jinja.Value {
	return jinja.from_seq(items.map(jinja.from_str(it)))
}

// root_view renders the root view around the encoded page. It receives
// page (the page's component, props, url and version), inertia (the
// element the app mounts in, holding the page), inertia_head (the head's
// tags), ssr (whether the server rendered the page) and the view data.
fn (st &State) root_view(mut r web.Request, p PageObject, encoded string) !string {
	mut tags := head.tags(r)!
	mut rendered := []string{}
	mut body := ''
	mut ssr := false
	if !st.no_ssr {
		rendered, body, ssr = server_render(mut r, encoded)
	}
	if !ssr {
		id := escape_html(st.root_id)
		body = '<script data-page="${id}" type="application/json">${encoded}</script><div id="${id}"></div>'
	}
	tags << foreign(tags, rendered)

	mut data := jinja.new_value_map()
	mut keys := st.view_data.keys()
	jsontext.sort_keys(mut keys)
	for key in keys {
		data.insert(jinja.from_str(key), to_json_value(st.view_data[key] or { nothing })!)
	}
	mut page := jinja.new_value_map()
	page.insert(jinja.from_str('component'), jinja.from_str(p.component))
	page.insert(jinja.from_str('props'), p.props)
	page.insert(jinja.from_str('url'), jinja.from_str(p.url))
	page.insert(jinja.from_str('version'), jinja.from_str(p.version))
	data.insert(jinja.from_str('page'), jinja.from_map(page))
	data.insert(jinja.from_str('ssr'), jinja.from_bool(ssr))
	view := if st.view != '' { st.view } else { 'app' }
	return r.render_view_with(view, jinja.from_map(data), {
		'inertia':      body
		'inertia_head': tags.join('\n')
	})
}

// escape_html escapes text as Go's html.EscapeString.
fn escape_html(s string) string {
	return s.replace_each(['&', '&amp;', "'", '&#39;', '<', '&lt;', '>', '&gt;', '"', '&#34;'])
}

// inertia_key returns the data-inertia attribute of an element's opening
// tag, or none.
fn inertia_key(element string) ?string {
	if !element.starts_with('<') {
		return none
	}
	end := element.index('>') or { return none }
	opening := element[..end]
	mut from := 0
	for {
		at := opening.index_after('data-inertia=', from) or { return none }
		from = at + 13
		if at == 0 || !opening[at - 1].is_space() || from >= opening.len {
			continue
		}
		quote := opening[from]
		if quote != `"` && quote != `'` {
			continue
		}
		mut i := from + 1
		for i < opening.len && opening[i] != `"` && opening[i] != `'` {
			i++
		}
		if i >= opening.len {
			return none
		}
		return opening[from + 1..i]
	}
	return none
}

// foreign returns the head elements that server-side rendering returned
// whose data-inertia key none of the head's tags has. The rest render the
// head's metadata again, from the head prop.
fn foreign(tags []string, rendered []string) []string {
	mut keys := map[string]bool{}
	for tag in tags {
		if key := inertia_key(tag) {
			keys[key] = true
		}
	}
	mut others := []string{}
	for element in rendered {
		if key := inertia_key(element) {
			if key in keys {
				continue
			}
		}
		others << element
	}
	return others
}

// location sends the browser on a full visit to url, such as a payment
// provider's page: an Inertia visit gets a 409 Conflict with
// X-Inertia-Location, and any other request a 302 redirect.
pub fn location(url string) web.Response {
	return web.html('').then(fn [url] (mut r web.Request, mut res web.Response) ! {
		res.body = ''
		if r.header_value(header_inertia) != '' {
			res.status = 409
			res.header.set_custom(header_location, url) or {}
		} else {
			res.status = 302
			res.header.set_custom('Location', url) or {}
		}
		res.header.delete_custom('Content-Type')
	})
}

// flash keeps a value under key for the flash field of the next page that
// renders, rather than its props, such as a toast after a form saves. The
// value lasts through redirects until a page shows it, and doesn't show
// again when the visitor goes back through the history. It panics on a
// route without the session middleware.
pub fn flash[T](mut r web.Request, key string, v T) {
	// The session keeps each value's JSON, so a number reaches the page
	// exactly as it encoded.
	encoded := jsontext.encode(v) or {
		panic('inertia.flash: the ${typeof[T]().name} flashed as "${key}" can\'t encode as JSON: ${err.msg()}')
	}
	mut s := r.session()
	mut flashed := session.value[map[string]string](mut s, flash_key) or { map[string]string{} }
	flashed[key] = encoded
	session.flash(mut s, flash_key, flashed)
}

// share adds a prop to the pages the request renders, such as from a
// route group's middleware or a handler:
//
//	inertia.share(r, 'tenant', 'acme')
//
// A page's own prop replaces a shared prop with the same name, and a
// dotted key such as auth.can merges into a shared auth. It panics on a
// route without the Middleware, or for a key that would replace the head
// prop.
pub fn share(r &web.Request, key string, v Value) {
	mut st := must_from(r, 'share')
	if is_head_prop(key) {
		panic('inertia.share: the shared prop "${key}" would replace the page\'s head, which Laravel sends as the prop "${head_prop}": rename it')
	}
	st.shared[key] = v
}

// encrypt_history encrypts the state of the page the request renders in
// the browser's history: encrypt_history(r), or encrypt_history(r, false)
// to keep this page's plain when Middleware.encrypt_history is on. It
// panics on a route without the Middleware.
pub fn encrypt_history(r &web.Request, enabled ...bool) {
	mut st := must_from(r, 'encrypt_history')
	st.encrypt = enabled.len == 0 || enabled[0]
}

// view_data gives the root view of the page the request renders a value,
// such as a theme class for its <html> element:
//
//	inertia.view_data(r, 'theme', 'dark')
//
// The page's component doesn't receive it, and an Inertia visit, which
// renders no root view, ignores it. It panics on a route without the
// Middleware.
pub fn view_data(r &web.Request, key string, v Value) {
	mut st := must_from(r, 'view_data')
	st.view_data[key] = v
}

// without_ssr renders the page the request renders in the browser even
// when server-side rendering is on, such as a page that needs the
// browser's globals. It panics on a route without the Middleware.
pub fn without_ssr(r &web.Request) {
	mut st := must_from(r, 'without_ssr')
	st.no_ssr = true
}

// preserve_big_integers writes the integers beyond JavaScript's safe range
// of the page the request renders as BigInt markers:
// preserve_big_integers(r), or preserve_big_integers(r, false) for this
// page when Middleware.preserve_big_integers is on. It panics on a route
// without the Middleware.
pub fn preserve_big_integers(r &web.Request, enabled ...bool) {
	mut st := must_from(r, 'preserve_big_integers')
	st.big_ints = enabled.len == 0 || enabled[0]
}

// preserve_fragment tells the client to keep the URL's fragment (such as
// #install) on the page the request redirects to, since browsers don't
// send fragments to the server. It panics on a route without the session
// middleware.
pub fn preserve_fragment(mut r web.Request) {
	mut s := r.session()
	session.flash(mut s, preserve_fragment_key, true)
}

// clear_history tells the client to drop its encrypted history on the
// next page, such as after the visitor signs out. It panics on a route
// without the session middleware.
pub fn clear_history(mut r web.Request) {
	mut s := r.session()
	session.flash(mut s, clear_history_key, true)
}

// server_render renders the page with the SSR server, when INERTIA_SSR is
// on. A server that is down, slow or fails leaves the page to the
// browser.
fn server_render(mut r web.Request, encoded string) ([]string, string, bool) {
	app := foundation.app_from(r) or { return []string{}, '', false }
	cfg := app.config.inertia
	if !cfg.ssr {
		return []string{}, '', false
	}
	mut url := cfg.ssr_url + '/render'
	mut assets := vite.from(r)
	hot, is_hot := assets.hot_url()
	if is_hot {
		url = hot + '/__inertia_ssr'
	}
	page, answered := post_page(url, encoded) or {
		web.report(r, error('inertia: server-side rendering at ${url} failed, so the page renders in the browser: ${err.msg()}'))
		return []string{}, '', false
	}
	// Vite's development server answers null while it warms up.
	if !answered {
		return []string{}, '', false
	}
	return page.head, page.body, true
}

// SsrPage is what the SSR server renders a page into.
struct SsrPage {
	head []string
	body string
}

// ssr_timeout is how long a page waits for the SSR server before it
// renders in the browser instead.
const ssr_timeout = 5 * time.second

fn post_page(url string, encoded string) !(SsrPage, bool) {
	if !url.starts_with('http://') && !url.starts_with('https://') {
		return error('the URL has no http:// or https:// scheme')
	}
	reply := http.fetch(
		url:           url
		method:        .post
		data:          encoded
		header:        http.new_header(key: .content_type, value: 'application/json')
		read_timeout:  ssr_timeout
		write_timeout: ssr_timeout
		max_retries:   1
	)!
	if reply.status_code != 200 {
		return error('the server answered ${reply.status_code} ${http.status_from_int(reply.status_code).str()}')
	}
	answer := jinja.from_json(reply.body)!
	if answer.is_none() {
		return SsrPage{}, false
	}
	mut tags := []string{}
	heads := answer.get_attr('head') or { jinja.none_value }
	if !heads.is_none() && !heads.is_undefined() {
		mut it := heads.try_iter()!
		for {
			item := it.next() or { break }
			tags << item.as_str() or { return error('the head holds ${item.kind()}, not strings') }
		}
	}
	body := answer.get_attr('body') or { jinja.none_value }
	return SsrPage{
		head: tags
		body: body.as_str() or { '' }
	}, true
}

// max_safe_integer is the largest integer JavaScript holds exactly,
// 2^53-1, as digits.
const max_safe_integer = '9007199254740991'

// big_integers returns a value with each integer beyond JavaScript's safe
// range as {"$bigint": "digits"}, the marker the client turns into a
// BigInt.
fn big_integers(v jinja.Value) !jinja.Value {
	match v.kind() {
		.number {
			number := jinja.marshal(v)!
			if unsafe_integer(number) {
				mut m := jinja.new_value_map()
				m.insert(jinja.from_str('$' + 'bigint'), jinja.from_str(number))
				return jinja.from_map(m)
			}
			return v
		}
		.seq, .iterable {
			mut items := []jinja.Value{}
			mut it := v.try_iter()!
			for {
				item := it.next() or { break }
				items << big_integers(item)!
			}
			return jinja.from_seq(items)
		}
		.map {
			mut m := jinja.new_value_map()
			mut it := v.try_iter()!
			for {
				key := it.next() or { break }
				m.insert(key, big_integers(v.get_item(key)!)!)
			}
			return jinja.from_map(m)
		}
		else {
			return v
		}
	}
}

// unsafe_integer reports whether a JSON number is an integer beyond
// JavaScript's safe range.
fn unsafe_integer(number string) bool {
	digits := number.trim_left('-')
	if digits == '' || !digits.bytes().all(it.is_digit()) {
		return false
	}
	return digits.len > max_safe_integer.len
		|| (digits.len == max_safe_integer.len && digits > max_safe_integer)
}
