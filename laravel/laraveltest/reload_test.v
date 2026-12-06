// The reload stream, as the Rust port's tests/views.rs checks it: while
// Vite's development server runs in debug mode, pages carry a script that
// listens on /_laravel/reload, which sends the process's boot ID and stays
// open; outside debug mode, the path is no route.
module laraveltest

import net
import os
import time
import laravel
import laravel.config
import laravel.routing
import laravel.view
import laravel.web

// reload_root is an application root with a head view, and Vite's hot
// file when hot.
fn reload_root(name string, hot bool) string {
	root := os.join_path(os.temp_dir(), 'reload_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	views := os.join_path(root, 'resources', 'views')
	os.mkdir_all(views) or { panic(err) }
	os.write_file(os.join_path(views, 'head.html'), '{{ vite(["resources/js/app.ts"]) }}') or {
		panic(err)
	}
	os.mkdir_all(os.join_path(root, 'public', 'build')) or { panic(err) }
	os.write_file(os.join_path(root, 'public', 'build', 'manifest.json'), '{"resources/js/app.ts": {"file": "assets/app-1a2b.js", "isEntry": true}}') or {
		panic(err)
	}
	if hot {
		os.write_file(os.join_path(root, 'public', 'hot'), 'http://localhost:5173') or {
			panic(err)
		}
	}
	return root
}

fn reload_client(root string, debug bool) &Client {
	return new(laravel.Options{
		root:   root
		env:    {
			'APP_ENV':   'testing'
			'APP_DEBUG': if debug { 'true' } else { 'false' }
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/head', fn (mut r web.Request) web.Response {
					return web.view('head', web.nothing)
				})
			}
		}
	})
}

fn test_pages_reload_once_the_server_restarts_while_vite_runs_in_debug() {
	hot := reload_root('hot', true)
	built := reload_root('built', false)
	defer {
		os.rmdir_all(hot) or {}
		os.rmdir_all(built) or {}
	}
	assert !reload_client(hot, false).get('/head').body().contains('EventSource')
	assert !reload_client(built, true).get('/head').body().contains('EventSource')

	client := reload_client(hot, true)
	html := client.get('/head').body()
	assert html.contains('src="http://localhost:5173/@vite/client"'), html
	assert html.contains('new EventSource("/_laravel/reload")'), html
	assert html.contains('laravel:restarted'), html

	res := client.get('/_laravel/reload').assert_ok().assert_header('Content-Type', 'text/event-stream')
	event := res.body()
	assert event.starts_with('event: boot\ndata: '), event
	boot := event.all_after('data: ').trim_space()
	assert boot == view.boot_id()
	assert html.contains('let boot = "${boot}";'), html
}

fn test_the_reload_stream_is_only_answered_in_debug_mode() {
	root := reload_root('production', true)
	defer {
		os.rmdir_all(root) or {}
	}
	reload_client(root, false).get('/_laravel/reload').assert_not_found()
}

fn test_the_server_keeps_the_reload_stream_open_until_it_stops() {
	root := reload_root('server', true)
	defer {
		os.rmdir_all(root) or {}
	}
	client := reload_client(root, true)
	mut probe := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := probe.addr()!.port()!
	probe.close()!
	mut server := client.app.server('127.0.0.1', port)!
	handle := server.handle()
	spawn fn [mut server] () {
		server.run() or {}
	}()
	handle.wait_till_running()!

	mut conn := net.dial_tcp('127.0.0.1:${port}')!
	conn.write_string('GET /_laravel/reload HTTP/1.1\r\nHost: localhost\r\n\r\n')!
	conn.set_read_timeout(2 * time.second)
	mut got := []u8{}
	mut buf := []u8{len: 1024}
	for !got.bytestr().contains('\n\n') || !got.bytestr().contains('data: ') {
		n := conn.read(mut buf)!
		got << buf[..n]
	}
	text := got.bytestr()
	assert text.starts_with('HTTP/1.1 200 OK\r\n'), text
	assert text.contains('Content-Type: text/event-stream'), text
	assert text.contains('event: boot\ndata: ${view.boot_id()}\n\n'), text

	// The stream stays open: nothing more comes for a while, and the
	// connection isn't closed.
	conn.set_read_timeout(500 * time.millisecond)
	if n := conn.read(mut buf) {
		assert n > 0, 'the server closed the stream'
	}
	conn.close() or {}
	handle.shutdown(timeout: time.second) or {}
}
