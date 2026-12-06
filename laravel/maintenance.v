module laravel

import context
import os
import crypto.rand
import laravel.console
import laravel.foundation
import laravel.jinja
import laravel.maintenance
import laravel.urls

// is_down_for_maintenance reports whether the application ctx carries is
// down for maintenance, from the down command until the up command:
//
//	if laravel.is_down_for_maintenance(ctx) {
//		return
//	}
//
// It panics when ctx carries no application.
pub fn is_down_for_maintenance(ctx context.Context) bool {
	app := foundation.app_from(ctx) or {
		panic('laravel.is_down_for_maintenance needs the context of an application')
	}
	return os.exists(down_file(app))
}

fn down_file(app &foundation.App) string {
	return maintenance.path(os.join_path(app.root, 'storage'))
}

fn maintenance_builtins() []Builtin {
	return [
		Builtin{'down', 'Put the application into maintenance mode (--redirect, --render, --retry, --refresh, --secret, --with-secret, --status=503)'},
		Builtin{'up', 'Bring the application out of maintenance mode'},
	]
}

// down_command runs down and up, and returns their exit code.
fn (a &Application) maintenance_command(name string, ctx context.Context, mut c console.Console) int {
	if name == 'up' {
		file := down_file(a.app)
		if !os.exists(file) {
			c.info('The application is already up.')
			return 0
		}
		os.rm(file) or { return failed_command(mut c, err) }
		c.success('The application is now live.')
		return 0
	}
	a.down(ctx, mut c) or { return failed_command(mut c, err) }
	return 0
}

fn (a &Application) down(ctx context.Context, mut c console.Console) ! {
	if is_down_for_maintenance(ctx) {
		c.info('The application is already down.')
		return
	}
	retry := int_option(c, 'retry', 0)!
	mut mode := maintenance.Mode{
		redirect: c.option('redirect', '')
		retry:    retry
		refresh:  int_option(c, 'refresh', 0)!
		secret:   c.option('secret', '')
		status:   int_option(c, 'status', 503)!
	}
	if c.has_option('with-secret') && mode.secret == '' {
		mode.secret = rand_text()
	}
	render := c.option('render', '')
	if render != '' {
		views := a.app.views or { return error("view `${render}` isn't defined") }
		if !views.has(render) {
			return error("view `${render}` isn't defined")
		}
		mut data := jinja.new_value_map()
		data.insert(jinja.from_str('retry_after'), jinja.from_int(retry))
		mode.template = views.render(ctx, foundation.ViewCall{
			name: render
			data: jinja.from_map(data)
		}) or { return error("view `${render}` couldn't be rendered: ${err.msg()}") }
	}
	maintenance.write(down_file(a.app), mode)!
	c.success('The application is now in maintenance mode.')
	if mode.secret != '' {
		c.info('You may bypass maintenance mode at `${urls.to(ctx, '/' + mode.secret)}`.')
	}
}

// rand_text returns 26 random characters of RFC 4648's base32 alphabet, as
// Go's rand.Text.
fn rand_text() string {
	alphabet := 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
	src := rand.bytes(26) or { panic(err) }
	mut out := []u8{len: 26}
	for i, b in src {
		out[i] = alphabet[b % 32]
	}
	return out.bytestr()
}
