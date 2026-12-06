module laravel

import context
import net
import time
import laravel.config
import laravel.console

fn reverb_app(change fn (mut cfg config.Config)) &Application {
	return new(Options{
		root:      '/nonexistent-laravel-root'
		env:       {
			'APP_ENV': 'testing'
		}
		configure: fn [change] (mut cfg config.Config, mut _ config.Env) {
			change(mut cfg)
		}
	}) or { panic(err) }
}

// The Go port's TestReverbStartNeedsAnApplicationWithCredentials.
fn test_reverb_start_needs_an_application_with_credentials() {
	mut a := reverb_app(fn (mut _ config.Config) {})
	mut c := console.parse([])
	a.reverb_start(context.background(), mut c) or {
		assert err.msg() == 'no Reverb application is configured; set `REVERB_APP_ID`, `REVERB_APP_KEY`, and `REVERB_APP_SECRET`'
	}

	a = reverb_app(fn (mut cfg config.Config) {
		cfg.reverb.apps = [config.new_reverb_app('app', 'key', '')]
	})
	a.reverb_start(context.background(), mut c) or {
		assert err.msg() == 'each Reverb application needs an ID, a key, and a secret'
	}

	a = reverb_app(fn (mut cfg config.Config) {
		cfg.reverb.apps = [config.new_reverb_app('app', 'key', 'secret')]
		cfg.reverb.tls_certificate = 'missing.pem'
	})
	mut on_any := console.parse(['--port=0'])
	a.reverb_start(context.background(), mut on_any) or {
		assert err.msg().contains('failed to read the TLS certificate'), err.msg()
		return
	}
	assert false, 'reverb:start ran without its certificate'
}

fn free_port() int {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0') or { panic(err) }
	addr := l.addr() or { panic(err) }
	l.close() or {}
	return addr.port() or { 0 }
}

fn run_reverb_start(app &Application, ctx context.Context, out &console.Console, done chan string) {
	mut a := unsafe { app }
	mut c := unsafe { out }
	a.reverb_start(ctx, mut c) or {
		done <- err.msg()
		return
	}
	done <- ''
}

// The Go port's TestReverbStartServesUntilStopped.
fn test_reverb_start_serves_until_stopped() {
	mut a := reverb_app(fn (mut cfg config.Config) {
		cfg.reverb.apps = [config.new_reverb_app('app', 'key', 'secret')]
	})
	port := free_port()
	parsed := console.parse(['--host=127.0.0.1', '--port=${port}', '--path=/ws/', '--debug'])
	mut c := &console.Console{
		args:    parsed.args
		options: parsed.options
		capture: true
	}
	mut background := context.background()
	ctx, cancel := context.with_cancel(mut background)
	done := chan string{cap: 1}
	spawn run_reverb_start(a, ctx, c, done)

	mut conn := &net.TcpConn(unsafe { nil })
	for attempt := 0; true; attempt++ {
		conn = net.dial_tcp('127.0.0.1:${port}') or {
			assert attempt < 100, 'reverb:start never listened'
			time.sleep(20 * time.millisecond)
			continue
		}
		break
	}
	conn.write_string('GET /ws/app/key?protocol=7 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n')!
	conn.set_read_deadline(time.now().add(5 * time.second))
	mut got := []u8{}
	mut buf := []u8{len: 4096}
	for !got.bytestr().contains('connection_established') {
		n := conn.read(mut buf)!
		got << buf[..n]
	}
	text := got.bytestr()
	assert text.starts_with('HTTP/1.1 101')
	// RFC 6455's example answer.
	assert text.contains('Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=')
	time.sleep(300 * time.millisecond)

	cancel()
	select {
		failure := <-done {
			assert failure == '', 'reverb:start returned ${failure}'
		}
		5 * time.second {
			assert false, "reverb:start didn't stop"
		}
	}
	conn.close() or {}
	lines := c.error_output().split_into_lines()
	assert lines[0] == 'Reverb running at `ws://127.0.0.1:${port}/ws`. Press Ctrl+C to stop.', lines[0]
	assert lines[1].starts_with('Connection `') && lines[1].ends_with('` opened.'), lines[1]
}
