module middleware

import laravel.urls
import laravel.web

// ValidateSignature lets a request through only when its URL is a signed
// URL that hasn't expired, such as one from urls.signed_route, and answers
// 403 otherwise: "Invalid signature." or "This link has expired.":
//
//	route.get('/unsubscribe/{user}', unsubscribe).name('unsubscribe').middleware(middleware.ValidateSignature{})
pub struct ValidateSignature {
pub:
	// ignore lists query parameters that may be added or changed, such as
	// utm_source, besides those that APP_SIGNED_URL_IGNORE lists.
	ignore []string
}

pub fn (m ValidateSignature) handle(mut r web.Request, next web.Next) web.Response {
	urls.verify(r, r.raw_path, r.raw_query, ...m.ignore) or {
		if err is urls.ExpiredSignature {
			return web.fail(web.HttpError{
				status:  403
				message: 'This link has expired.'
				cause:   err
			})
		}
		if err is urls.InvalidSignature {
			return web.fail(web.HttpError{
				status:  403
				message: 'Invalid signature.'
				cause:   err
			})
		}
		return web.fail(err)
	}
	return next(mut r)
}
