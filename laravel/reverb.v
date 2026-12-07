module laravel

import context
import os
import time
import laravel.config
import laravel.console
import laravel.reverb

// reverb_start runs a Reverb server, which browsers connect to with
// Laravel Echo and the application publishes broadcasts through, until
// SIGINT or SIGTERM: reverb:start, with --host, --port and --path in place
// of the Reverb configuration's, and --debug to show each connection,
// subscription and message.
fn (mut a Application) reverb_start(ctx context.Context, mut c console.Console) ! {
	mut settings := a.app.config.reverb
	if c.has_option('host') {
		settings.host = c.option('host', settings.host)
	}
	if c.has_option('port') {
		text := c.option('port', '')
		port := text.int()
		if port.str() != text.trim_left('+') || text == '' {
			return error('invalid value "${text}" for flag -port: expected a whole number')
		}
		if port < 0 || port > 65535 {
			return error('invalid value "${text}" for flag -port: expected a number from 0 to 65535')
		}
		settings.port = port
	}
	if c.has_option('path') {
		settings.path = c.option('path', '')
	}
	if settings.apps.len == 0 {
		return error('no Reverb application is configured; set `REVERB_APP_ID`, `REVERB_APP_KEY`, and `REVERB_APP_SECRET`')
	}
	for app in settings.apps {
		if app.id == '' || app.key == '' || app.secret == '' {
			return error('each Reverb application needs an ID, a key, and a secret')
		}
	}
	address := join_host_port(settings.host, settings.port)
	mut scheme := 'ws'
	listener := if settings.tls_certificate != '' {
		scheme = 'wss'
		tls := reverb.tls_config(settings.tls_certificate, settings.tls_key, a.app.config.app.base_path)!
		reverb.Acceptor(reverb.listen_tls(address, tls) or {
			return error('failed to listen on `${address}`: ${err.msg()}')
		})
	} else {
		reverb.Acceptor(reverb.listen_tcp(address) or {
			return error('failed to listen on `${address}`: ${err.msg()}')
		})
	}
	mut path := settings.path.trim('/')
	if path != '' {
		path = '/' + path
	}
	debug := c.flag_bool('debug')
	log, activities := if debug { reverb.new_log() } else { reverb.ActivityLog{}, chan reverb.Activity{} }
	mut named := listener
	c.info('Reverb running at `${scheme}://${named.addr()}${path}`. Press Ctrl+C to stop.')

	mut background := ctx
	stopped, stop := context.with_cancel(mut background)
	stopper := fn [stop] (_ os.Signal) {
		stop()
	}
	os.signal_opt(.int, stopper) or {}
	os.signal_opt(.term, stopper) or {}
	served := chan string{cap: 1}
	spawn run_reverb(stopped, listener, settings, log, served)
	for {
		select {
			failure := <-served {
				if failure != '' {
					return error(failure)
				}
				return
			}
			activity := <-activities {
				if activity.failed() {
					c.warn(activity.str())
				} else {
					c.info(activity.str())
				}
			}
			100 * time.millisecond {}
		}
	}
}

fn run_reverb(ctx context.Context, listener reverb.Acceptor, settings config.Reverb, log reverb.ActivityLog, served chan string) {
	mut l := listener
	reverb.serve(ctx, mut l, settings, log) or {
		served <- err.msg()
		return
	}
	served <- ''
}

// join_host_port joins a host and a port as Go's net.JoinHostPort does,
// bracketing an IPv6 address.
fn join_host_port(host string, port int) string {
	if host.contains(':') {
		return '[${host}]:${port}'
	}
	return '${host}:${port}'
}
