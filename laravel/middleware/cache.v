module middleware

import crypto.sha256
import time
import laravel.web

// etag_limit is the largest body that gets an ETag.
const etag_limit = 1 << 20

// CacheHeaders sets HTTP caching headers on the successful (2xx) answers
// to GET and HEAD requests. A Cache-Control header the handler set is
// kept.
//
//	route.middleware(middleware.CacheHeaders{public: true, max_age: time.hour, etag: true}).get('/pricing', pricing.show)
pub struct CacheHeaders {
pub:
	// public lets shared caches, such as a CDN, keep the response.
	public bool
	// private keeps it to the visitor's browser, before public.
	private bool
	// no_cache makes caches ask the application before they reuse it.
	no_cache bool
	// no_store keeps every cache from keeping it.
	no_store bool
	// must_revalidate keeps caches from serving it stale without asking.
	must_revalidate bool
	// max_age is how long caches may keep it fresh.
	max_age time.Duration
	// shared_max_age is how long shared caches may keep it fresh, in place
	// of max_age for proxies and CDNs.
	shared_max_age time.Duration
	// immutable tells caches the body won't change while it's fresh.
	immutable bool
	// etag makes an ETag header from the body, and answers 304 Not
	// Modified with no body when the request's If-None-Match names it. An
	// ETag the handler set is kept and compared. Bodies larger than 1 MiB
	// get none.
	etag bool
}

pub fn (m CacheHeaders) handle(mut r web.Request, next web.Next) web.Response {
	mut res := next(mut r)
	status := if res.status == 0 { 200 } else { res.status }
	if (r.method != 'GET' && r.method != 'HEAD') || status < 200 || status > 299 {
		return res
	}
	control := m.control()
	if control != '' && (res.header.get_custom('Cache-Control') or { '' }) == '' {
		res.header.set_custom('Cache-Control', control) or {}
	}
	if !m.etag || status != 200 || res.body == '' {
		return res
	}
	mut etag := res.header.get_custom('ETag') or { '' }
	if etag == '' {
		if res.body.len > etag_limit {
			return res
		}
		sum := sha256.sum(res.body.bytes())
		etag = '"' + sum[..16].hex() + '"'
		res.header.set_custom('ETag', etag) or {}
	}
	if has_etag(r.header_value('If-None-Match'), etag) {
		res.status = 304
		res.body = ''
		for name in ['Content-Length', 'Content-Type', 'Content-Encoding'] {
			res.header.delete_custom(name)
		}
	}
	return res
}

// control returns the Cache-Control header's value.
fn (m CacheHeaders) control() string {
	mut directives := []string{}
	if m.private {
		directives << 'private'
	}
	if m.public && !m.private {
		directives << 'public'
	}
	if m.no_cache {
		directives << 'no-cache'
	}
	if m.no_store {
		directives << 'no-store'
	}
	if m.must_revalidate {
		directives << 'must-revalidate'
	}
	if m.max_age > 0 {
		directives << 'max-age=${i64(m.max_age / time.second)}'
	}
	if m.shared_max_age > 0 {
		directives << 's-maxage=${i64(m.shared_max_age / time.second)}'
	}
	if m.immutable {
		directives << 'immutable'
	}
	return directives.join(', ')
}

// has_etag reports whether an If-None-Match header lists etag. It compares
// weakly, so a W/ prefix is ignored.
fn has_etag(header string, etag_in string) bool {
	etag := etag_in.trim_string_left('W/')
	for part in header.split(',') {
		tag := part.trim_space().trim_string_left('W/')
		if tag == '*' || tag == etag {
			return true
		}
	}
	return false
}
