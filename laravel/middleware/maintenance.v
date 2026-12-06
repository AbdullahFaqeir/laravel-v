module middleware

import os
import laravel.date
import laravel.foundation
import laravel.maintenance
import laravel.web

// PreventRequestsDuringMaintenance answers 503 Service Unavailable while
// the application is down for maintenance: from the down command until
// the up command. It runs as global middleware, so requests stop before
// any route middleware or handler.
//
// While the application is down, a request still goes through when its
// path matches one of except or of the paths given to down, or when it
// carries a valid bypass cookie. Visiting the secret path given to down
// (such as /my-secret) sets that cookie for 12 hours, and redirects to /.
//
// The answers carry the Retry-After and Refresh headers down was given.
// down's --redirect sends the stopped requests to one path, and --render
// answers with a prerendered view in place of the error page.
pub struct PreventRequestsDuringMaintenance {
pub:
	// except are the path patterns that keep answering while the
	// application is down, where * stands for any text, such as
	// webhooks/*.
	except []string
}

pub fn (m PreventRequestsDuringMaintenance) handle(mut r web.Request, next web.Next) web.Response {
	app := foundation.app_from(r.ctx) or { return next(mut r) }
	// The down file is read on every request, so down and up from another
	// process take effect at once.
	mode, problem := maintenance.read(maintenance.path(os.join_path(app.root, 'storage'))) or {
		return next(mut r)
	}
	if err := problem {
		// A down file that can't be read still means down.
		web.report(r, err)
	}

	path := r.path.trim('/')
	now := date.now(r)
	if mode.secret != '' && path == mode.secret.trim('/') {
		return web.redirect('/').with_cookie(maintenance.bypass_cookie(mode.secret, now.add(maintenance.bypass_lifetime)))
	}
	if mode.secret != '' {
		if c := r.cookie(maintenance.cookie_name) {
			if maintenance.valid_bypass(c.value, mode.secret, now) {
				return next(mut r)
			}
		}
	}
	if r.path_is(...m.except) || r.path_is(...mode.except) {
		return next(mut r)
	}
	if mode.redirect != '' && path != mode.redirect.trim('/') {
		return web.redirect('/' + mode.redirect.trim_left('/'))
	}

	status := if mode.status == 0 { 503 } else { mode.status }
	mut headers := map[string]string{}
	if mode.retry > 0 {
		headers['Retry-After'] = mode.retry.str()
	}
	if mode.refresh > 0 {
		headers['Refresh'] = mode.refresh.str()
	}
	if mode.template != '' {
		mut res := web.html(mode.template).with_status(status)
		for name, value in headers {
			res.header.set_custom(name, value) or {}
		}
		return res
	}
	return web.fail(web.HttpError{
		status:  status
		headers: headers
	})
}
