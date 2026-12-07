// The Go port's log_test.go tests that V can run.
module laraveltest

import context
import io
import net
import os
import time
import x.json2
import laravel
import laravel.config
import laravel.console
import laravel.log
import laravel.regexp
import laravel.routing
import laravel.terminal
import laravel.web

@[heap]
struct Buffer {
mut:
	text string
}

fn (mut b Buffer) write(buf []u8) !int {
	b.text += buf.bytestr()
	return buf.len
}

fn user_routes(mut route routing.Router, _ &config.Config) {
	route.get('/users/{user}', fn (mut r web.Request) web.Response {
		return web.text('user ${r.path_value('user')}')
	})
}

fn test_local_request_log_lines_are_short() {
	mut logged := &Buffer{}
	logger := log.new(laravel.new_request_lines(log.new_text_handler(logged), logged,
		terminal.Colors.plain))
	c := new(laravel.Options{
		root:   os.temp_dir()
		logger: logger
		routes: laravel.Routes{
			api: user_routes
		}
		env:    {
			'APP_ENV': 'local'
		}
	})
	c.get('/api/users/7').assert_ok()
	c.get('/api/users/Taylor%20Otwell').assert_ok()
	logger.warn(context.background(), 'the cache is cold', log.attr('store', 'memory'))
	lines := logged.text.split('\n')
	assert regexp.must_compile(r'^GET     200  /api/users/7  \d+\.\dms$').match_string(lines[0]), 'the request was logged as ${lines[0]}'
	assert regexp.must_compile(r'^GET     200  /api/users/Taylor Otwell  \d+\.\dms$').match_string(lines[1]), 'the request for a path with a space was logged as ${lines[1]}'
	assert lines[2].contains('level=WARN msg="the cache is cold" store=memory'), 'the warning was logged as ${lines[2]}'
}

fn test_daily_channel_writes_todays_file_at_its_own_level_and_keeps_the_newest_days() {
	base := os.join_path(os.temp_dir(), 'laravel_daily_${os.getpid()}')
	logs := os.join_path(base, 'storage', 'logs')
	os.mkdir_all(logs)!
	defer {
		os.rmdir_all(base) or {}
	}
	for name in ['laravel-2026-01-01.log', 'laravel-2026-01-02.log', 'laravel-2026-01-03.log',
		'laravel-notes.log'] {
		os.write_file(os.join_path(logs, name), '')!
	}
	mut c := new(laravel.Options{
		root:   base
		routes: laravel.Routes{
			api: user_routes
		}
		env:    {
			'LOG_CHANNEL':       'daily'
			'LOG_DAILY_LEVEL':   'warning'
			'LOG_DAILY_FORMAT':  'json'
			'LOG_DAILY_DAYS':    '2'
		}
	})
	c.get('/api/users/7').assert_ok()
	c.app.logger.warn(context.background(), 'the cache is cold', log.attr('store', 'memory'))
	c.app.close()
	today := 'laravel-${time.now().ymmdd()}.log'
	mut names := os.ls(logs)!
	names.sort()
	assert names == ['laravel-2026-01-03.log', today, 'laravel-notes.log']
	written := os.read_file(os.join_path(logs, today))!
	lines := written.trim_space().split('\n')
	assert lines.len == 1 && lines[0].contains('"level":"warning","message":"the cache is cold","store":"memory"'), 'today\'s file holds ${written}'
}

fn test_invalid_log_channels_are_all_reported() {
	laravel.new(laravel.Options{
		root:      os.temp_dir()
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.log.channels = [config.LogChannel{
				name: 'slack'
			}, config.LogChannel{
				name:   'stdout'
				format: 'xml'
			}, config.LogChannel{
				name: 'stderr'
			}, config.LogChannel{
				name: 'stderr'
			}]
		}
	}) or {
		for want in [
			'log: "slack" isn\'t a log channel: stderr, stdout, daily, or laravel-cloud-socket',
			'log: the stdout channel\'s format is "xml", which isn\'t text or json',
			'log: the stderr channel is listed twice',
		] {
			assert err.msg().contains(want), '${err.msg()}\nwant it to contain ${want}'
		}
		return
	}
	assert false, 'new succeeded, want the invalid channels reported'
}

// TestPackageLogLevelsFilterByCallerPackage: V names the package with
// Logger.in_package, where Go finds it from the caller.
fn test_package_log_levels_filter_by_package() {
	mut buf := &Buffer{}
	base := log.new_text_handler(buf, level: log.level_debug)
	logger := log.new(laravel.new_package_levels(base, log.level_warn, {
		'laravel': log.level_debug
	})).in_package('laravel')
	logger.debug(context.background(), 'visible from the framework')
	assert buf.text.contains('visible from the framework'), buf.text
	buf.text = ''
	strict := log.new(laravel.new_package_levels(base, log.level_warn, {
		'sms': log.level_debug
	})).in_package('app/orders')
	strict.info(context.background(), 'suppressed info')
	strict.warn(context.background(), 'visible warn')
	assert !buf.text.contains('suppressed info') && buf.text.contains('visible warn'), buf.text
	nested := log.new(laravel.new_package_levels(base, log.level_warn, {
		'sms': log.level_debug
	})).in_package('app/sms')
	nested.debug(context.background(), 'a trailing segment matches')
	assert buf.text.contains('a trailing segment matches'), buf.text
}

@[heap]
struct Received {
mut:
	lines chan string
}

fn serve_lines(mut listener net.TcpListener, mut received Received) {
	mut conn := listener.accept() or { return }
	mut reader := io.new_buffered_reader(reader: conn)
	for {
		line := reader.read_line() or { break }
		received.lines <- line
	}
	conn.close() or {}
}

fn read_received(mut received Received) json2.Any {
	select {
		line := <-received.lines {
			return json2.decode[json2.Any](line) or { panic(err) }
		}
		5 * time.second {
			assert false, 'Laravel Cloud\'s socket received no line'
		}
	}
	return json2.Any(json2.null)
}

// without_keys writes a JSON object without some keys, its keys sorted.
fn without_keys(v json2.Any, keys ...string) string {
	mut m := v.as_map()
	for k in keys {
		m.delete(k)
	}
	return log_sorted_json(json2.Any(m))
}

fn log_sorted_json(v json2.Any) string {
	if v is map[string]json2.Any {
		mut keys := v.keys()
		keys.sort()
		return '{' + keys.map('"${it}":${log_sorted_json(v[it] or { json2.Any(json2.null) })}').join(',') + '}'
	}
	return v.json_str()
}

fn test_laravel_cloud_socket_channel_writes_json_lines_with_context_grouped() {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer {
		listener.close() or {}
	}
	addr := listener.addr()!
	mut received := &Received{
		lines: chan string{cap: 8}
	}
	spawn serve_lines(mut listener, mut received)
	mut c := new(laravel.Options{
		root:   os.temp_dir()
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/orders/{order}', fn (mut r web.Request) web.Response {
					ctx := log.with(r, log.attr('tenant', 'acme'))
					logger := log.from(r)
					logger.with(log.attr('shipment', 'ups')).info(ctx, 'order shipped',
						log.group('order', log.attr('id', 42)))
					logger.with_group('billing').warn(ctx, 'card retry', log.attr('msg',
						'keep'), log.attr('level', 2))
					return web.no_content()
				})
			}
		}
		env:    {
			'LOG_CHANNEL':              'laravel-cloud-socket'
			'LARAVEL_CLOUD_LOG_SOCKET': 'tcp://${addr}'
		}
	})
	defer {
		c.app.close()
	}
	c.get('/api/orders/42', headers: {
		'Cloud-Request-ID': '11111111-2222-3333-4444-555555555555'
	}).assert_status(204)
	first := read_received(mut received)
	fm := first.as_map()
	assert (fm['request_id'] or { json2.Any('') }).str() != ''
	at := (fm['time'] or { json2.Any('') }).str()
	assert at.ends_with('Z') && at.contains('T'), 'the time is ${at}, want RFC 3339 in UTC'
	assert without_keys(first, 'request_id', 'time') == '{"cloud_request_id":"11111111-2222-3333-4444-555555555555","context":{"tenant":"acme"},"level":"info","message":"order shipped","order":{"id":42},"shipment":"ups"}'
	second := read_received(mut received)
	assert without_keys(second, 'request_id', 'time') == '{"billing":{"level":2,"msg":"keep"},"cloud_request_id":"11111111-2222-3333-4444-555555555555","context":{"tenant":"acme"},"level":"warning","message":"card retry"}'
}

fn test_invalid_cloud_request_id_header_is_ignored() {
	mut logs := &Buffer{}
	c := new(laravel.Options{
		root:   os.temp_dir()
		logger: log.new(log.new_context_handler(log.new_json_handler(logs)))
		routes: laravel.Routes{
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/ping', fn (mut r web.Request) web.Response {
					web.report(r, error('probe'))
					return web.no_content()
				})
			}
		}
	})
	for bad in ['bad id with spaces', 'line1\nforged=1', 'a'.repeat(129)] {
		logs.text = ''
		c.get('/api/ping', headers: {
			'Cloud-Request-ID': bad
		})
		entry := json2.decode[json2.Any](logs.text) or { panic('invalid JSON ${logs.text}: ${err}') }
		assert 'cloud_request_id' !in entry.as_map(), 'invalid Cloud-Request-ID ${bad} was logged'
	}
}

struct FailingCommand {}

fn (f FailingCommand) name() string {
	return 'orders:fail'
}

fn (f FailingCommand) description() string {
	return 'Fail an order'
}

fn (f FailingCommand) run(_ context.Context, mut _ console.Console) ! {
	return error('command declined')
}

// A command's failure reaches the daily files with the command's name,
// and not the terminal, where the console prints it.
fn test_a_failed_command_is_reported_to_the_files_with_its_name() {
	base := os.join_path(os.temp_dir(), 'laravel_cmdlog_${os.getpid()}')
	os.mkdir_all(base)!
	defer {
		os.rmdir_all(base) or {}
	}
	mut a := laravel.new(laravel.Options{
		root:     base
		commands: [console.Command(FailingCommand{})]
		env:      {
			'LOG_CHANNEL':      'daily'
			'LOG_DAILY_FORMAT': 'json'
			'LOG_LEVEL':        'debug'
		}
	})!
	mut c := console.parse([])
	c.capture = true
	assert a.run_command('orders:fail', mut c) == 1
	a.close()
	written := os.read_file(os.join_path(base, 'storage', 'logs', 'laravel-${time.now().ymmdd()}.log'))!
	lines := written.trim_space().split('\n')
	assert lines.len == 2, written
	assert lines[0].contains('"level":"error","message":"command declined"') && lines[0].contains('"command":"orders:fail"'), lines[0]
	assert lines[1].contains('"level":"debug","message":"command finished","exit_code":1,'), lines[1]
}
