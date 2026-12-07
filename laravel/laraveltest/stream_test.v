// Streamed responses, from the Go port's web/response_test.go and
// web/web_test.go: plain streams, JSON arrays, server-sent events, and
// bodies that fail part way.
module laraveltest

import context
import io
import net
import os
import sync
import time
import laravel
import laravel.config
import laravel.httpclient
import laravel.routing
import laravel.view
import laravel.web

// StreamReports records what the application reports.
@[heap]
struct StreamReports {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	items []string
	teams []string
}

fn (mut s StreamReports) add(err IError, team string) {
	s.mu.lock()
	s.items << err.msg()
	s.teams << team
	s.mu.unlock()
}

fn (mut s StreamReports) all() []string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.items.clone()
}

fn stream_views(name string, files map[string]string) string {
	root := os.join_path(os.temp_dir(), 'stream_views_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	for path, text in files {
		full := os.join_path(root, 'resources', 'views', path)
		os.mkdir_all(os.dir(full)) or { panic(err) }
		os.write_file(full, text) or { panic(err) }
	}
	return root
}

fn stream_routes(mut route routing.Router, _ &config.Config) {
	route.get('/', fn (mut r web.Request) web.Response {
		return web.stream(fn (mut w web.StreamWriter) ! {
			w.write_string('step one\nstep two\n')!
		})
	})
	route.get('/json', fn (mut r web.Request) web.Response {
		return web.stream_json[map[string]int](fn (send fn (map[string]int) !) ! {
			for id in 0 .. 3 {
				send({
					'id': id
				})!
			}
		})
	})
	route.get('/empty', fn (mut r web.Request) web.Response {
		return web.stream_json[int](fn (_ fn (int) !) ! {})
	})
	route.get('/keyed', fn (mut r web.Request) web.Response {
		return web.JsonStream[int]{
			key:   'ids'
			items: fn (send fn (int) !) ! {
				send(1)!
				send(2)!
			}
		}.response()
	})
	route.get('/keyed-empty', fn (mut r web.Request) web.Response {
		return web.JsonStream[int]{
			key:   'ids'
			items: fn (_ fn (int) !) ! {}
		}.response()
	})
	route.get('/events', fn (mut r web.Request) web.Response {
		return web.events(fn (yield fn (web.Event) bool) {
			_ = yield(web.Event{
				data: 'one\ntwo'
			}) && yield(web.Event{
				name: 'bad\nname'
				data: 'skipped'
			}) && yield(web.Event{
				name: 'task'
				data: web.event_data({
					'id': 1
				})
				id:   '7'
			})
		})
	})
	route.get('/ended', fn (mut r web.Request) web.Response {
		return web.EventStream{
			events: fn (_ fn (web.Event) bool) {}
			end:    web.Event{
				name: 'done'
				data: 'bye'
			}
		}.response()
	})
	route.get('/ok', fn (mut r web.Request) web.Response {
		return web.stream_events(fn (send fn (web.Event) !) ! {
			send(web.Event{
				data: 'one'
			})!
			send(web.event('custom', {
				'n': 2
			}))!
		})
	})
	route.get('/without-end', fn (mut r web.Request) web.Response {
		return web.EventStream{
			stream:            fn (send fn (web.Event) !) ! {
				send(web.Event{
					data: 'only'
				})!
			}
			end:               web.Event{
				name: 'done'
				data: 'ignored'
			}
			without_end_event: true
		}.response()
	})
	route.get('/fail', fn (mut r web.Request) web.Response {
		return web.stream_events(fn (send fn (web.Event) !) ! {
			send(web.Event{
				data: 'first'
			})!
			return error('upstream failed')
		})
	})
	route.get('/json-fail', fn (mut r web.Request) web.Response {
		return web.stream_json[int](fn (send fn (int) !) ! {
			send(1)!
			return error('the connection to the database was lost')
		})
	})
}

fn stream_client(mut reports StreamReports) &Client {
	return new(laravel.Options{
		env:    {
			'APP_DEBUG': 'false'
		}
		errors: web.Errors{
			report: fn [mut reports] (ctx context.Context, err IError) {
				team := if value := ctx.value('team') {
					if value is string { value } else { '' }
				} else {
					''
				}
				reports.add(err, team)
			}
		}
		routes: laravel.Routes{
			web: stream_routes
		}
	}, Setup{})
}

// caught runs f and returns what it panicked with, or ''.
fn caught(f fn ()) string {
	mut got := &StreamCaught{}
	catch_into(f, mut got)
	return got.msg
}

struct StreamCaught {
mut:
	msg string
}

fn catch_into(f fn (), mut got StreamCaught) {
	defer {
		if msg := recover() {
			got.msg = '${msg}'
		}
	}
	f()
}

// TestStreamsSendTheirBodyAsItIsMade.
fn test_streams_send_their_body_as_it_is_made() {
	mut reports := &StreamReports{}
	c := stream_client(mut reports)
	c.get('/').assert_ok().assert_header('X-Accel-Buffering', 'no').assert_header('Content-Type',
		'text/plain; charset=utf-8').assert_see('step one\nstep two\n')
	c.get('/json').assert_header('Content-Type', 'application/json').assert_exact_json([
		{
			'id': 0
		},
		{
			'id': 1
		},
		{
			'id': 2
		},
	])
	c.get('/empty').assert_exact_json([]int{})

	events := c.get('/events').assert_ok().assert_header('Content-Type', 'text/event-stream').assert_header('Cache-Control',
		'no-cache')
	assert events.body() == 'event: update\ndata: one\ndata: two\n\n' +
		'event: task\ndata: {"id":1}\nid: 7\n\n' + 'event: update\ndata: </stream>\n\n'
	// The event with a line break in its name was reported and skipped.
	assert reports.all() == ["web: an event's name can't contain line breaks: \"bad\\nname\""]

	assert c.get('/ended').body() == 'event: done\ndata: bye\n\n'
}

// TestStreamedDownloadsAndKeyedJSONStreams, its keyed streams.
fn test_keyed_json_streams() {
	mut reports := &StreamReports{}
	c := stream_client(mut reports)
	c.get('/keyed').assert_header('Content-Type', 'application/json').assert_exact_json({
		'ids': [1, 2]
	})
	c.get('/keyed-empty').assert_exact_json({
		'ids': []int{}
	})
}

// TestStreamEventsStreamsAndStopsWithoutEndEventOnError: through the test
// client, which panics as the Go port's does at the server's abort.
fn test_stream_events_stream_and_stop_without_the_end_event_on_an_error() {
	mut reports := &StreamReports{}
	c := stream_client(mut reports)
	assert c.get('/ok').body() == 'event: update\ndata: one\n\nevent: custom\ndata: {"n":2}\n\nevent: update\ndata: </stream>\n\n'
	assert c.get('/without-end').body() == 'event: update\ndata: only\n\n'

	msg := caught(fn [c] () {
		c.get('/fail')
	})
	assert msg == 'GET /fail: web: the streamed body failed part way: upstream failed, and the connection was cut'
	assert reports.all() == ['upstream failed']
}

// TestStreamingResponsesKeepMiddlewareContext: a stream renders and
// reports with the context its middleware gave the request.
fn test_streaming_responses_keep_the_middleware_context() {
	root := stream_views('context', {
		'tasks/row.html': '<li>{{ team }}:{{ task }}</li>'
	})
	defer {
		os.rmdir_all(root) or {}
	}
	mut reports := &StreamReports{}
	with_team := web.middleware_func(fn (mut r web.Request, next web.Next) web.Response {
		r.with_value('team', 'acme')
		view.share(mut r, 'team', 'acme')
		return next(mut r)
	})
	c := new(laravel.Options{
		root:   root
		errors: web.Errors{
			report: fn [mut reports] (ctx context.Context, err IError) {
				team := if value := ctx.value('team') {
					if value is string { value } else { '' }
				} else {
					''
				}
				reports.add(err, team)
			}
		}
		routes: laravel.Routes{
			web: fn [with_team] (mut route routing.Router, _ &config.Config) {
				route.get('/events', fn (mut r web.Request) web.Response {
					return web.EventStream{
						events: fn (yield fn (web.Event) bool) {
							yield(web.Event{
								name: 'task-added'
								data: web.partial('tasks.row', {
									'task': 'Ship <it>'
								})
							})
						}
						end:    web.Event{
							name: 'done'
							data: 'bye'
						}
					}.response()
				}).middleware(with_team)
				route.get('/stream-error', fn (mut r web.Request) web.Response {
					return web.stream(fn (mut _ web.StreamWriter) ! {
						return error('stream broke')
					})
				}).middleware(with_team)
			}
		}
	}, Setup{})
	// TestAnEventsViewRendersWithTheRequest: the view is escaped HTML.
	assert c.get('/events').body() == 'event: task-added\ndata: <li>acme:Ship &lt;it&gt;</li>\n\nevent: done\ndata: bye\n\n'

	msg := caught(fn [c] () {
		c.get('/stream-error')
	})
	assert msg.contains('stream broke'), msg
	assert reports.all() == ['stream broke']
	assert reports.teams == ['acme']
}

// stream_server serves a test client's application on a free port.
fn stream_server(c &Client) !(int, fn ()) {
	mut probe := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := probe.addr()!.port()!
	probe.close()!
	mut server := c.app.server('127.0.0.1', port)!
	handle := server.handle()
	spawn fn [mut server] () {
		server.run() or {}
	}()
	handle.wait_till_running()!
	return port, fn [handle] () {
		handle.shutdown(timeout: time.second) or {}
	}
}

// raw_get sends a GET and reads what comes back until the server closes
// the connection.
fn raw_get(port int, path string) !string {
	mut conn := net.dial_tcp('127.0.0.1:${port}')!
	defer {
		conn.close() or {}
	}
	conn.write_string('GET ${path} HTTP/1.1\r\nHost: localhost\r\n\r\n')!
	conn.set_read_timeout(3 * time.second)
	mut got := []u8{}
	mut buf := []u8{len: 4096}
	for {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		got << buf[..n]
	}
	return got.bytestr()
}

// dechunk decodes a chunked body, and reports whether it had its last,
// empty chunk.
fn dechunk(body string) (string, bool) {
	mut out := ''
	mut rest := body
	for rest.contains('\r\n') {
		size := rest.all_before('\r\n').parse_int(16, 64) or { return out, false }
		rest = rest.all_after('\r\n')
		if size == 0 {
			return out, true
		}
		if rest.len < size {
			return out + rest, false
		}
		out += rest[..size]
		rest = rest[size..].trim_string_left('\r\n')
	}
	return out, false
}

// TestAJSONStreamThatFailsIsReportedAndCutShort, and the server's side of
// TestStreamEventsStreamsAndStopsWithoutEndEventOnError and
// TestStreamsSendTheirBodyAsItIsMade.
fn test_the_server_sends_streams_in_chunks_and_cuts_one_that_fails() {
	mut reports := &StreamReports{}
	c := stream_client(mut reports)
	port, stop := stream_server(c)!
	defer {
		stop()
	}

	plain := raw_get(port, '/')!
	assert plain.starts_with('HTTP/1.1 200 OK\r\n'), plain
	assert plain.contains('Transfer-Encoding: chunked\r\n'), plain
	assert plain.contains('Connection: close\r\n'), plain
	assert !plain.contains('Content-Length'), plain
	body, ended := dechunk(plain.all_after('\r\n\r\n'))
	assert body == 'step one\nstep two\n' && ended

	failed := raw_get(port, '/json-fail')!
	cut, complete := dechunk(failed.all_after('\r\n\r\n'))
	assert cut == '[1' && !complete, failed

	events := raw_get(port, '/fail')!
	sent, finished := dechunk(events.all_after('\r\n\r\n'))
	assert sent == 'event: update\ndata: first\n\n' && !finished, events

	// The reports are made on the server's threads.
	deadline := time.now().add(2 * time.second)
	for reports.all().len < 2 && time.now() < deadline {
		time.sleep(10 * time.millisecond)
	}
	mut all := reports.all()
	all.sort()
	assert all == ['the connection to the database was lost', 'upstream failed']
}

// A client that leaves cancels the request, which an event stream that
// waits for its next event sees.
fn test_a_client_that_leaves_cancels_a_waiting_event_stream() {
	mut seen := &StreamReports{}
	c := new(laravel.Options{
		routes: laravel.Routes{
			web: fn [mut seen] (mut route routing.Router, _ &config.Config) {
				route.get('/wait', fn [mut seen] (mut r web.Request) web.Response {
					// The producer keeps the request itself, whose context
					// the stream cancels, rather than a copy.
					request := &r
					return web.stream_events(fn [mut seen, request] (send fn (web.Event) !) ! {
						send(web.Event{
							data: 'ready'
						})!
						mut req := unsafe { request }
						for _ in 0 .. 300 {
							if !(req.err() is none) {
								seen.add(error('canceled'), '')
								return
							}
							time.sleep(10 * time.millisecond)
						}
						seen.add(error('never canceled'), '')
					})
				})
			}
		}
	}, Setup{})
	port, stop := stream_server(c)!
	defer {
		stop()
	}
	mut conn := net.dial_tcp('127.0.0.1:${port}')!
	conn.write_string('GET /wait HTTP/1.1\r\nHost: localhost\r\n\r\n')!
	conn.set_read_timeout(2 * time.second)
	mut got := []u8{}
	mut buf := []u8{len: 1024}
	for !got.bytestr().contains('data: ready') {
		n := conn.read(mut buf)!
		got << buf[..n]
	}
	conn.close()!
	deadline := time.now().add(3 * time.second)
	for seen.all().len == 0 && time.now() < deadline {
		time.sleep(10 * time.millisecond)
	}
	assert seen.all() == ['canceled']
}

// UpstreamBody is a proxied body that records whether it was closed.
@[heap]
struct UpstreamBody {
mut:
	data   []u8
	at     int
	closed bool
}

fn (mut b UpstreamBody) read(mut buf []u8) !int {
	if b.at >= b.data.len {
		return io.Eof{}
	}
	n := copy(mut buf, b.data[b.at..])
	b.at += n
	return n
}

fn (mut b UpstreamBody) close() {
	b.closed = true
}

// TestFilesAnswerRangeRequestsAndDownloadsAreNamed and
// TestStreamedDownloadsAndKeyedJSONStreams' download.
fn test_files_answer_range_requests_and_downloads_are_named() {
	dir := os.join_path(os.temp_dir(), 'stream_files_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	report := os.join_path(dir, 'report.txt')
	os.write_file(report, '0123456789')!
	mut finished := &StreamReports{}
	c := new(laravel.Options{
		routes: laravel.Routes{
			web: fn [report, dir, mut finished] (mut route routing.Router, _ &config.Config) {
				route.get('/', fn [report] (mut r web.Request) web.Response {
					return web.file(report)
				})
				route.post('/', fn [report] (mut r web.Request) web.Response {
					return web.file(report)
				})
				route.get('/download', fn [report] (mut r web.Request) web.Response {
					return web.download(report, 'Résumé "final".txt')
				})
				route.get('/missing', fn [dir] (mut r web.Request) web.Response {
					return web.file(os.join_path(dir, 'nope.txt'))
				})
				route.get('/export', fn [mut finished] (mut r web.Request) web.Response {
					r.on_finish(fn [mut finished] () {
						finished.add(error('finished'), '')
					})
					mut body := &UpstreamBody{
						data: 'id,name\n1,Taylor\n'.bytes()
					}
					return web.attachment('export.csv', body)
				})
				route.get('/users.csv', fn (mut r web.Request) web.Response {
					return web.stream_download('users.csv', fn (mut w web.StreamWriter) ! {
						w.write_string('name\nTaylor\n')!
					})
				})
			}
		}
	}, Setup{})

	c.get('/').assert_ok().assert_header('Content-Type', 'text/plain; charset=utf-8').assert_header_missing('Content-Disposition').assert_see('0123456789')
	c.with_header('Range', 'bytes=2-4').get('/').assert_status(206).assert_header('Content-Range',
		'bytes 2-4/10')
	// A range describes a GET. On a POST, the whole file is the answer.
	c.request('POST', '/',
		headers: {
			'Range':    'bytes=2-4'
			'If-Match': '"other"'
		}
	).assert_ok().assert_see('0123456789')
	c.get('/download').assert_ok().assert_header('Content-Disposition', 'attachment; filename="R_sum_ _final_.txt"; filename*=UTF-8\'\'R%C3%A9sum%C3%A9%20%22final%22.txt').assert_see('0123456789')
	c.get('/missing').assert_not_found()
	c.get('/export').assert_ok().assert_header('Content-Type', 'text/csv; charset=utf-8').assert_header('Content-Disposition',
		'attachment; filename="export.csv"').assert_see('1,Taylor')
	assert finished.all() == ['finished'], "on_finish didn't run once the response was sent"
	c.get('/users.csv').assert_ok().assert_header('Content-Type', 'text/csv; charset=utf-8').assert_header('Content-Disposition',
		'attachment; filename="users.csv"').assert_see('name\nTaylor\n')
}

// TestAProxiedResponsePassesOnItsStatusHeadersAndBody.
fn test_a_proxied_response_passes_on_its_status_headers_and_body() {
	mut body := &UpstreamBody{
		data: '%PDF-1.7 report'.bytes()
	}
	c := new(laravel.Options{
		// The api group sets no cookies of its own.
		routes: laravel.Routes{
			api: fn [mut body] (mut route routing.Router, _ &config.Config) {
				route.get('/report', fn [mut body] (mut r web.Request) web.Response {
					mut header := httpclient.Header(map[string][]string{})
					header.set('Content-Type', 'application/pdf')
					header.set('Content-Range', 'bytes 0-14/15')
					header.set('Connection', 'X-Hop')
					header.set('X-Hop', 'one connection')
					header.set('Keep-Alive', 'timeout=5')
					header.set('Set-Cookie', 'tracker=1')
					upstream := &httpclient.Stream{
						status: 206
						header: header
						body:   body
					}
					return web.proxy(upstream).with_header('Content-Disposition', 'attachment; filename="report.pdf"')
				})
			}
		}
	}, Setup{})
	res := c.get('/api/report').assert_status(206).assert_header('Content-Type', 'application/pdf').assert_header('Content-Range',
		'bytes 0-14/15').assert_header('Content-Disposition', 'attachment; filename="report.pdf"').assert_see('%PDF-1.7 report')
	for name in ['Connection', 'X-Hop', 'Keep-Alive', 'Set-Cookie'] {
		assert res.header(name) == '', 'the ${name} header was passed on'
	}
	assert body.closed, "the proxied body wasn't closed"
}
