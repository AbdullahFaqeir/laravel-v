module middleware

import crypto.subtle
import laravel.cookie
import laravel.crypt
import laravel.web

const csrf_header = 'X-CSRF-TOKEN'
const csrf_cookie = 'XSRF-TOKEN'
const csrf_cookie_header = 'X-XSRF-TOKEN'

// ValidateCSRFToken protects against cross-site request forgery, as the
// Go port's: a request that changes state passes when the browser says it
// came from the same origin (Sec-Fetch-Site), or when it carries the
// session's token in the _token field, the X-CSRF-TOKEN header, or the
// X-XSRF-TOKEN header that JavaScript copies from the XSRF-TOKEN cookie.
// It needs the session, so it runs inside StartSession.
pub struct ValidateCSRFToken {
pub:
	// except lists paths that skip the check, such as 'webhooks/*'.
	except []string
	// origin_only trusts only Sec-Fetch-Site and sends no XSRF-TOKEN.
	origin_only bool
	// allow_same_site lets requests from the same site, another
	// subdomain, through as well.
	allow_same_site bool
}

pub fn (m ValidateCSRFToken) handle(mut r web.Request, next web.Next) web.Response {
	if !r.has_session() {
		return web.fail(error('middleware: ValidateCSRFToken needs a session: it must run inside the StartSession middleware'))
	}
	m.check(mut r) or { return web.fail(err) }
	res := next(mut r)
	if m.origin_only {
		return res
	}
	mut s := r.session()
	return res.with_cookie(lasting_as_session(session_settings(r), csrf_cookie, s.token()))
}

fn (m ValidateCSRFToken) check(mut r web.Request) ! {
	if r.method in ['GET', 'HEAD', 'OPTIONS'] {
		return
	}
	if m.except.len > 0 && r.path_is(...m.except) {
		return
	}
	site := r.header_value('Sec-Fetch-Site')
	if site == 'same-origin' || (site == 'same-site' && m.allow_same_site) {
		return
	}
	if m.origin_only {
		return web.HttpError{
			status:  403
			message: 'Origin mismatch.'
		}
	}
	sent := csrf_token(mut r)!
	mut s := r.session()
	if sent == '' || subtle.constant_time_compare(sent.bytes(), s.token().bytes()) != 1 {
		return web.HttpError{
			status:  419
			message: 'CSRF token mismatch.'
		}
	}
}

struct TokenBody {
	token string @[json: '_token']
}

fn csrf_token(mut r web.Request) !string {
	r.parse_input()!
	if body := r.bind[TokenBody]() {
		if body.token != '' {
			return body.token
		}
	}
	header := r.header_value(csrf_header)
	if header != '' {
		return header
	}
	xsrf := r.header_value(csrf_cookie_header)
	if xsrf == '' {
		return ''
	}
	encrypts, _ := encrypts_cookie(r, csrf_cookie)
	if !encrypts {
		return xsrf
	}
	encrypter := crypt.from(r)!
	return cookie.decrypt(encrypter, csrf_cookie, xsrf) or { '' }
}
