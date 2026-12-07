module view

import laravel.foundation
import laravel.jinja
import laravel.urls

// route_helper is `route("posts.show", post)`: the URL of a named route.
// Positional arguments fill the route's parameters in order; keyword
// arguments fill them by name, and the rest go in the query string. A map,
// such as a model, fills a parameter with its id, or with the field the
// parameter names, as {post:slug} does.
fn route_helper(mut state jinja.State, args []jinja.Value) !jinja.Value {
	positional, kwargs := jinja.split_kwargs(args)
	if positional.len == 0 {
		return jinja.error_of(.missing_argument)
	}
	name := jinja.string_arg(state, positional[0])!
	ctx := context_of(state)!
	app := foundation.app_from(ctx) or { return jinja.new_error(.invalid_operation, 'route() needs the application') }
	if app.routes == unsafe { nil } {
		return jinja.new_error(.invalid_operation, 'urls: no route is named "${name}"')
	}
	lookup := app.routes
	named := lookup(name) or { return jinja.new_error(.invalid_operation, 'urls: no route is named "${name}"') }
	mut placeholders := placeholders_of(named.domain.replace('.', '/'))
	placeholders << placeholders_of(named.uri)
	mut params := urls.Params{}
	values := positional[1..]
	if values.len > placeholders.len {
		return jinja.new_error(.invalid_operation, 'the route "${name}" takes ${placeholders.len} parameters, not ${values.len}')
	}
	for i, value in values {
		p := placeholders[i]
		params[p.name] = route_param(value, p.field)!
	}
	mut kw := unsafe { kwargs }
	for key in kw.keys() {
		value := kw.get(key) or { jinja.none_value }
		mut field := ''
		for p in placeholders {
			if p.name == key {
				field = p.field
			}
		}
		params[key] = route_param(value, field)!
	}
	url := urls.route(ctx, name, params) or { return jinja.new_error(.invalid_operation, err.msg()) }
	return jinja.from_str(url)
}

struct Placeholder {
	name  string
	field string
}

// placeholders lists a route pattern's parameters in order, with the
// field each one names after a colon.
fn placeholders_of(pattern string) []Placeholder {
	mut out := []Placeholder{}
	for segment in pattern.split('/') {
		if !(segment.starts_with('{') && segment.ends_with('}')) {
			continue
		}
		inner := segment[1..segment.len - 1].trim_right('?').trim_string_right('...')
		out << Placeholder{
			name:  inner.all_before(':')
			field: if inner.contains(':') { inner.all_after(':') } else { '' }
		}
	}
	return out
}

// route_param is a route parameter's text: a string or a number as it
// prints, or a map's id, or the field the parameter names.
fn route_param(value jinja.Value, field string) !string {
	match value.kind() {
		.string, .number {
			return value.display()
		}
		.map {
			key := if field != '' { field } else { 'id' }
			item := value.get_attr(key) or { jinja.undefined }
			if item.kind() in [.string, .number] {
				return item.display()
			}
			if field == '' {
				return jinja.new_error(.invalid_operation, 'a route parameter given a map uses its `id`, which this one doesn\'t have: pass the value itself, such as `post.slug`')
			}
			return jinja.new_error(.invalid_operation, 'the map has no `${field}` for `{..:${field}}` to fill the placeholder with')
		}
		else {
			return jinja.new_error(.invalid_operation, 'a route parameter must be a string, a number or a map with an `id`, not ${value.kind()}')
		}
	}
}
