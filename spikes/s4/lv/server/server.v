// Package server runs the kernel on fasthttp, V's event-loop HTTP server.
// net.http's thread-per-connection pool can be stalled by a few idle
// connections, so the framework serves through fasthttp instead.
module server

import fasthttp
import net.http
import lv.web
import lv.kernel

fn text_of(buf []u8, s fasthttp.Slice) string {
	return buf[s.start..s.start + s.len].bytestr()
}

fn handle(req fasthttp.HttpRequest) !fasthttp.HttpResponse {
	mut k := unsafe { &kernel.Kernel(req.user_data) }
	target := text_of(req.buffer, req.path)
	path := target.all_before('?')
	mut r := web.Request{
		method: text_of(req.buffer, req.method)
		path:   if path.len > 1 { path.trim_right('/') } else { path }
		body:   text_of(req.buffer, req.body)
	}
	for line in text_of(req.buffer, req.header_fields).split('\r\n') {
		name := line.all_before(':').trim_space()
		if name != '' && line.contains(':') {
			r.header.add_custom(name, line.all_after(':').trim_space()) or {}
		}
	}
	res := k.run(mut r)
	mut head := 'HTTP/1.1 ${res.status} ${http.status_from_int(res.status).str()}\r\n'
	for key in res.header.keys() {
		for v in res.header.custom_values(key) {
			head += '${key}: ${v}\r\n'
		}
	}
	head += 'Content-Length: ${res.body.len}\r\n\r\n'
	return fasthttp.HttpResponse{
		content: (head + res.body).bytes()
	}
}

pub fn new(k &kernel.Kernel, host string, port int) !&fasthttp.Server {
	return fasthttp.new_server(fasthttp.ServerConfig{
		family:    .ip
		host:      host
		port:      port
		handler:   handle
		user_data: voidptr(k)
	})
}

pub fn serve(k &kernel.Kernel, host string, port int) ! {
	mut s := new(k, host, port)!
	s.run()!
}
