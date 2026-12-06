module urls

import context
import crypto.hmac
import crypto.sha256
import encoding.hex
import time
import laravel.crypt
import net.urllib
import laravel.date

// InvalidSignature is a signed URL whose signature doesn't match it: it
// was changed, or signed with another key, or isn't signed.
pub struct InvalidSignature {
	Error
}

pub fn (e InvalidSignature) msg() string {
	return 'urls: invalid signature'
}

// ExpiredSignature is a signed URL whose expiry has passed.
pub struct ExpiredSignature {
	Error
}

pub fn (e ExpiredSignature) msg() string {
	return 'urls: signed URL has expired'
}

// signed_route returns the URL of a named route with a signature, which
// verify checks, so a link in an email works without a session:
//
//	link := urls.signed_route(ctx, 'unsubscribe', {'user': user.id.str()})!
//
// The signature is an HMAC-SHA256 of the URL with APP_KEY, as Laravel's
// is. It fails without APP_KEY, or when a parameter is named signature or
// expires.
pub fn signed_route(ctx context.Context, name string, params Params) !string {
	return signed_route_with(ctx, 'urls.signed_route', name, params, Params{})
}

// temporary_signed_route returns a signed URL of a named route that stops
// working after lifetime.
pub fn temporary_signed_route(ctx context.Context, name string, lifetime time.Duration, params Params) !string {
	return temporary_signed_route_until(ctx, name, date.now(ctx).add(lifetime), params)
}

// temporary_signed_route_until returns a signed URL of a named route that
// stops working at expires.
pub fn temporary_signed_route_until(ctx context.Context, name string, expires time.Time, params Params) !string {
	return signed_route_with(ctx, 'urls.temporary_signed_route_until', name, params, {
		'expires': expires.unix().str()
	})
}

// temporary_signed_url returns a signed URL of a path and query that stops
// working after lifetime.
pub fn temporary_signed_url(ctx context.Context, path string, lifetime time.Duration, query Params) !string {
	return temporary_signed_url_until(ctx, path, date.now(ctx).add(lifetime), query)
}

// temporary_signed_url_until returns a signed URL of a path and query that
// stops working at expires.
pub fn temporary_signed_url_until(ctx context.Context, path string, expires time.Time, query Params) !string {
	app := app_of(ctx, 'urls.temporary_signed_url_until')
	key := app.config.app.key
	if key == '' {
		return error(crypt.error_missing_key)
	}
	reserved(query) or { return error('urls: ${err.msg()}') }
	mut values := query.clone()
	values['expires'] = expires.unix().str()
	link := join(app.config.app.url, '/' + path.trim_left('/')) + '?' + encode_query(values)
	return sign(key, link)
}

fn signed_route_with(ctx context.Context, function string, name string, params Params, signed Params) !string {
	app := app_of(ctx, function)
	key := app.config.app.key
	if key == '' {
		return error(crypt.error_missing_key)
	}
	reserved(params) or { return error('urls: route "${name}": ${err.msg()}') }
	mut all := signed.clone()
	for k, v in params {
		all[k] = v
	}
	path := route_path(app, name, all)!
	return sign(key, link_of(app.config.app.url, path))
}

fn reserved(params Params) ! {
	for name in ['signature', 'expires'] {
		if name in params {
			return error('"${name}" is reserved in signed URLs, so rename the parameter')
		}
	}
}

fn sign(key string, link string) string {
	separator := if link.contains('?') { '&' } else { '?' }
	return link + separator + 'signature=' + mac(key, link).hex()
}

fn mac(key string, link string) []u8 {
	return hmac.new(key.bytes(), link.bytes(), sha256.sum, sha256.block_size)
}

// verify checks a signed URL, given as the path and the query that the
// client sent, such as a request's raw_path and raw_query: it fails with
// InvalidSignature unless APP_KEY or one of APP_PREVIOUS_KEYS signed it,
// and with ExpiredSignature once its expiry has passed. The query
// parameters that APP_SIGNED_URL_IGNORE lists, and those that ignore
// lists, may be added or changed, but never expires. Use the
// middleware.ValidateSignature middleware on a route, or verify in its
// handler:
//
//	urls.verify(r, r.raw_path, r.raw_query) or { return web.abort(403) }
pub fn verify(ctx context.Context, path string, raw_query string, ignore ...string) ! {
	app := app_of(ctx, 'urls.verify')
	mut ignored := app.config.app.signed_url_ignore.clone()
	ignored << ignore
	verify_ignoring(ctx, path, raw_query, ignored)!
}

// verify_strict checks a signed URL as verify does, with no parameter
// ignored, not even those APP_SIGNED_URL_IGNORE lists, so nothing may
// change what the signature allows.
pub fn verify_strict(ctx context.Context, path string, raw_query string) ! {
	verify_ignoring(ctx, path, raw_query, []string{})!
}

fn verify_ignoring(ctx context.Context, path string, raw_query string, ignore []string) ! {
	app := app_of(ctx, 'urls.verify')
	key := app.config.app.key
	if key == '' {
		return error(crypt.error_missing_key)
	}
	mut signatures, mut expiries, mut kept := []string{}, []string{}, []string{}
	for pair in raw_query.split('&') {
		name := pair.all_before('=')
		value := if pair.contains('=') { pair.all_after('=') } else { '' }
		if name == 'signature' {
			signatures << value
		} else if name == 'expires' {
			expiries << value
			kept << pair
		} else if pair == '' || name in ignore {
			continue
		} else {
			kept << pair
		}
	}
	if signatures.len != 1 || expiries.len > 1 {
		return InvalidSignature{}
	}
	mut signed := join(app.config.app.url, path)
	if kept.len > 0 {
		signed += '?' + kept.join('&')
	}
	given := hex.decode(signatures[0]) or { return InvalidSignature{} }
	mut valid := false
	mut keys := [key]
	keys << app.config.app.previous_keys
	for candidate in keys {
		if hmac.equal(given, mac(candidate, signed)) {
			valid = true
		}
	}
	if !valid {
		return InvalidSignature{}
	}
	if expiries.len == 1 {
		at := parse_unix(expiries[0]) or { return InvalidSignature{} }
		if date.now(ctx).unix() > at {
			return ExpiredSignature{}
		}
	}
}

// parse_unix reads a Unix time as Go's strconv.ParseInt does: an optional
// sign and decimal digits.
fn parse_unix(s string) ?i64 {
	digits := if s.starts_with('-') || s.starts_with('+') { s[1..] } else { s }
	if digits == '' || !digits.bytes().all(it.is_digit()) || digits.len > 19 {
		return none
	}
	return s.i64()
}

// encode_query encodes values sorted by key, as Go's url.Values.Encode
// does.
fn encode_query(values Params) string {
	mut keys := values.keys()
	keys.sort()
	return keys.map(urllib.query_escape(it) + '=' + urllib.query_escape(values[it])).join('&')
}
