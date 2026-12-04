module laravel

import context
import os
import time
import fasthttp
import sync.stdatomic
import net.http
import laravel.console
import laravel.foundation
import laravel.web

// call runs the command named by words[0] (serve when empty) and returns
// the process exit code.
pub fn (mut a Application) call(words []string) int {
	name := if words.len > 0 && !words[0].starts_with('--') { words[0] } else { 'serve' }
	rest := if words.len > 0 && !words[0].starts_with('--') { words[1..] } else { words }
	mut c := console.parse(rest)
	return a.run_command(name, mut c)
}

pub fn (mut a Application) run_command(name string, mut c console.Console) int {
	ctx := a.context()
	for cmd in builtin_commands() {
		if cmd.name() == name {
			return a.run_builtin(name, ctx, mut c)
		}
	}
	for cmd in a.commands {
		if cmd.name() == name {
			cmd.run(ctx, mut c) or {
				c.error(err.msg())
				return 1
			}
			return 0
		}
	}
	c.error('Command "${name}" is not defined. Run `list` to see the available commands.')
	return 1
}

struct Builtin {
	name        string
	description string
}

fn (b Builtin) name() string {
	return b.name
}

fn (b Builtin) description() string {
	return b.description
}

fn (b Builtin) run(_ context.Context, mut _ console.Console) ! {}

fn builtin_commands() []console.Command {
	return [
		console.Command(Builtin{'serve', 'Serve the application (--host, --port)'}),
		Builtin{'list', 'List the available commands'},
		Builtin{'route:list', 'List the registered routes'},
		Builtin{'about', 'Display basic information about the application'},
	]
}

fn (mut a Application) run_builtin(name string, _ context.Context, mut c console.Console) int {
	match name {
		'list' {
			mut rows := [][]string{}
			mut all := builtin_commands()
			all << a.commands
			all.sort(a.name() < b.name())
			for cmd in all {
				rows << [cmd.name(), cmd.description()]
			}
			c.line('Laravel for V ${version}\n')
			c.table(['Command', 'Description'], rows)
		}
		'route:list' {
			mut rows := [][]string{}
			for r in a.router.routes {
				rows << [r.method, r.uri, r.name, r.group]
			}
			c.table(['Method', 'URI', 'Name', 'Group'], rows)
			c.line('\n  Showing [${rows.len}] routes')
		}
		'about' {
			cfg := a.app.config
			c.table(['Environment', ''], [
				['Application Name', cfg.app.name],
				['Laravel Version', version],
				['V Version', 'V ${@VCURRENTHASH}'],
				['Environment', cfg.app.env.str()],
				['Debug Mode', if cfg.app.debug { 'ENABLED' } else { 'OFF' }],
				['URL', cfg.app.url],
			])
		}
		'serve' {
			host := c.option('host', a.app.config.server.host)
			port := c.option('port', a.app.config.server.port.str()).int()
			a.serve(host, port) or {
				c.error(err.msg())
				return 1
			}
		}
		else {}
	}
	return 0
}

// serve runs the HTTP server until SIGINT or SIGTERM, then drains in-flight
// requests for up to SERVER_SHUTDOWN_TIMEOUT seconds. It uses fasthttp's
// event loop: net.http keeps a thread per open connection, so a few idle
// connections could stall it.
pub fn (mut a Application) serve(host string, port int) ! {
	mut s := a.server(host, port)!
	h := s.handle()
	timeout := a.app.config.server.shutdown_timeout
	// The signal handler only raises a flag: it runs on the event loop's
	// thread, and shutdown() waits for that loop, so calling it there would
	// deadlock. A watcher thread performs the shutdown instead.
	mut stop := stdatomic.new_atomic(false)
	stopper := fn [mut stop] (_ os.Signal) {
		stop.store(true)
	}
	os.signal_opt(.int, stopper) or {}
	os.signal_opt(.term, stopper) or {}
	spawn fn [h, timeout, mut stop] () {
		for !stop.load() {
			time.sleep(50 * time.millisecond)
		}
		eprintln('\nShutting down...')
		h.shutdown(timeout: timeout * time.second) or { eprintln(err) }
	}()
	println('\n  INFO  Server running on [http://${host}:${port}].\n\n  Press Ctrl+C to stop the server\n')
	s.run()!
}

// server builds the HTTP server without starting it.
pub fn (a &Application) server(host string, port int) !&fasthttp.Server {
	return fasthttp.new_server(fasthttp.ServerConfig{
		family:    if host.contains(':') { .ip6 } else { .ip }
		host:      host
		port:      port
		handler:   handle_fasthttp
		user_data: voidptr(a)
	})
}

fn slice_text(buf []u8, s fasthttp.Slice) string {
	return buf[s.start..s.start + s.len].bytestr()
}

fn handle_fasthttp(req fasthttp.HttpRequest) !fasthttp.HttpResponse {
	a := unsafe { &Application(req.user_data) }
	mut r := web.new_request(slice_text(req.buffer, req.method), slice_text(req.buffer, req.path))
	r.body = slice_text(req.buffer, req.body)
	for line in slice_text(req.buffer, req.header_fields).split('\r\n') {
		if i := line.index(':') {
			name := line[..i].trim_space()
			if name != '' {
				r.header.add_custom(name, line[i + 1..].trim_space()) or {}
			}
		}
	}
	res := a.handle(mut r)
	is_head := r.method == 'HEAD'
	mut head := 'HTTP/1.1 ${res.status} ${http.status_from_int(res.status).str()}\r\n'
	for key in res.header.keys() {
		if key.to_lower() == 'content-length' {
			continue
		}
		for v in res.header.custom_values(key) {
			head += '${key}: ${v.replace_each(['\r', '', '\n', ''])}\r\n'
		}
	}
	head += 'Content-Length: ${res.body.len}\r\n\r\n'
	return fasthttp.HttpResponse{
		content: if is_head { head.bytes() } else { (head + res.body).bytes() }
	}
}

// for tests and commands that need the app value directly
pub fn (a &Application) foundation() &foundation.App {
	return a.app
}
