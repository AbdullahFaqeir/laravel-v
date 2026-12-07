module laravel

import strings
import laravel.console
import laravel.jsontext
import laravel.web

// RouteFilter is what route:list's options keep. Empty fields keep every
// route.
struct RouteFilter {
	path    string
	method  string
	name    string
	handler string
}

fn (f RouteFilter) keeps(route web.Route) bool {
	answers := route.methods.len == 0 || route.methods.any(it.to_upper() == f.method.to_upper())
	return route.uri.contains(f.path) && route.name.contains(f.name)
		&& route.handler.contains(f.handler) && (f.method == '' || answers)
}

// list_routes prints the routes, as the Go port's route:list does: a
// table, or JSON, with each route's middleware under it on request.
fn (a &Application) list_routes(mut c console.Console, filter RouteFilter, as_json bool, with_middleware bool) ! {
	// The health check answers before routing, so it comes first.
	mut routes := []web.Route{}
	if a.health != '' {
		routes << web.Route{
			uri:     a.health
			methods: ['GET', 'HEAD']
			handler: 'health check'
		}
	}
	for route in a.table.routes {
		routes << route.info()
	}
	for route in a.table.fallbacks {
		routes << route.info()
	}
	rows := routes.filter(filter.keeps(it))
	if as_json {
		mut b := strings.new_builder(256)
		b.write_u8(`[`)
		for i, row in rows {
			if i > 0 {
				b.write_u8(`,`)
			}
			b.write_string('{"domain":${jsontext.encode(row.domain)!},"methods":${json_strings(row.methods)},"uri":${jsontext.encode(row.uri)!},"name":${jsontext.encode(row.name)!},"handler":${jsontext.encode(row.handler)!},"middleware":${json_strings(row.middleware)}}')
		}
		b.write_u8(`]`)
		c.line(b.str())
		return
	}
	if rows.len == 0 {
		c.info('No routes found.')
		return
	}
	domains := rows.any(it.domain != '')
	names := rows.any(it.name != '')
	mut headers := ['Method']
	if domains {
		headers << 'Domain'
	}
	headers << 'URI'
	if names {
		headers << 'Name'
	}
	headers << 'Handler'
	mut cells := [][]string{}
	for row in rows {
		methods := if row.methods.len > 0 { row.methods.join('|') } else { 'ANY' }
		mut cell := [c.paint(.accent, methods)]
		if domains {
			cell << row.domain
		}
		cell << row.uri
		if names {
			cell << row.name
		}
		cell << row.handler
		cells << cell
		// Each middleware gets a line of its own under the handler.
		if with_middleware {
			for name in row.middleware {
				mut line := []string{len: headers.len}
				line[line.len - 1] = '⇂ ' + name
				cells << line
			}
		}
	}
	builtin_table(mut c, headers, cells)
}

fn json_strings(values []string) string {
	mut parts := []string{}
	for value in values {
		parts << jsontext.encode(value) or { '""' }
	}
	return '[' + parts.join(',') + ']'
}
