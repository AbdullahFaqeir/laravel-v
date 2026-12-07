// SERVER_MAX_CONNECTIONS, as the Go port's serve limits its listener with
// netutil.LimitListener: past the limit a connection waits until another
// closes.
module laraveltest

import net
import time
import laravel
import laravel.config
import laravel.routing
import laravel.web

fn read_answer(mut conn net.TcpConn, wait time.Duration) !string {
	conn.set_read_timeout(wait)
	mut got := []u8{}
	mut buf := []u8{len: 1024}
	for !got.bytestr().contains('\r\n\r\nok') {
		n := conn.read(mut buf)!
		if n <= 0 {
			break
		}
		got << buf[..n]
	}
	return got.bytestr()
}

fn test_the_server_holds_no_more_connections_than_server_max_connections() {
	client := new(laravel.Options{
		env:    {
			'APP_ENV':                'testing'
			'SERVER_MAX_CONNECTIONS': '2'
		}
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/ok', fn (mut r web.Request) web.Response {
					return web.text('ok')
				})
			}
		}
	})
	assert client.app.config().server.max_connections == 2
	mut probe := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := probe.addr()!.port()!
	probe.close()!
	mut server := client.app.server('127.0.0.1', port)!
	handle := server.handle()
	spawn fn [mut server] () {
		server.run() or {}
	}()
	handle.wait_till_running()!
	defer {
		handle.shutdown(timeout: time.second) or {}
	}
	request := 'GET /ok HTTP/1.1\r\nHost: localhost\r\n\r\n'
	mut first := net.dial_tcp('127.0.0.1:${port}')!
	first.write_string(request)!
	assert read_answer(mut first, 2 * time.second)!.contains('200 OK')
	mut second := net.dial_tcp('127.0.0.1:${port}')!
	second.write_string(request)!
	assert read_answer(mut second, 2 * time.second)!.contains('200 OK')
	// The third waits in the backlog while two are open.
	mut third := net.dial_tcp('127.0.0.1:${port}')!
	third.write_string(request)!
	if answer := read_answer(mut third, 400 * time.millisecond) {
		assert answer == '', 'answered past the limit: ${answer}'
	}
	first.close()!
	assert read_answer(mut third, 2 * time.second)!.contains('200 OK')
	second.close() or {}
	third.close() or {}
}
