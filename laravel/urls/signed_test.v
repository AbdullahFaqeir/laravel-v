// Signed URLs, as the Go port's signed_test.go checks them.
module urls

import context
import time
import laravel.config
import laravel.crypt
import laravel.date
import laravel.foundation

const signing_key = 'base64:2fl+Ktvkfl+Fuz4Qp/A75G2RTiWVA/ZoKZvp6fiiM10='

@[params]
struct Signer {
	key           string = signing_key
	previous_keys []string
	ignore        []string
	root          string = 'http://localhost'
	at            i64    = 1_900_000_000
}

// signer is the context of an application that signs with the Go port's
// test key, at a stopped time.
fn signer(s Signer) context.Context {
	routes := {
		'home':     '/'
		'invoices': '/invoices/{invoice}'
	}
	app := &foundation.App{
		config: config.Config{
			app: config.App{
				url:               s.root
				key:               s.key
				previous_keys:     s.previous_keys
				signed_url_ignore: s.ignore
			}
		}
		routes: fn [routes] (name string) ?foundation.NamedRoute {
			uri := routes[name] or { return none }
			return foundation.NamedRoute{
				uri: uri
			}
		}
	}
	mut clock := date.new_clock()
	clock.stop_at(time.unix(s.at))
	return date.with_clock(foundation.with_app(context.background(), app), clock)
}

fn query_of(link string) string {
	return link.all_after('?')
}

fn verifies(ctx context.Context, path string, query string, ignore ...string) string {
	verify(ctx, path, query, ...ignore) or {
		if err is InvalidSignature {
			return 'invalid'
		}
		if err is ExpiredSignature {
			return 'expired'
		}
		return err.msg()
	}
	return 'ok'
}

fn test_signed_urls_match_laravel_classic() {
	signed := 'http://localhost/invoices/1?expires=2000000000&signature=f3721b4dfac03380e99b29a5e9cf416e4d307bfcec9972cfbc5d55bb419cdb7f'
	ctx := signer(at: 2_000_000_000 - 3600)

	got := temporary_signed_route(ctx, 'invoices', time.hour, {
		'invoice': '1'
	})!
	assert got == signed
	assert verifies(ctx, '/invoices/1', query_of(signed)) == 'ok'

	earlier := signer(at: 1_000_000_000)
	expires := time.unix(2_000_000_000)
	assert temporary_signed_route_until(earlier, 'invoices', expires, {
		'invoice': '1'
	})! == signed
	assert temporary_signed_url_until(earlier, '/invoices/1', expires, {})! == signed
	assert temporary_signed_url(ctx, 'invoices/1', time.hour, {})! == signed
}

fn test_verify() {
	ctx := signer()
	signed := temporary_signed_route(ctx, 'invoices', time.hour, {
		'invoice': '1'
		'plan':    'pro'
	})!
	query := query_of(signed)
	cases := [
		['intact', '/invoices/1', query, 'ok'],
		['trailing slash', '/invoices/1/', query, 'ok'],
		['another path', '/invoices/2', query, 'invalid'],
		['changed value', '/invoices/1', query.replace_once('plan=pro', 'plan=max'), 'invalid'],
		['added parameter', '/invoices/1', 'admin=1&' + query, 'invalid'],
		['no signature', '/invoices/1', 'plan=pro', 'invalid'],
		['two signatures', '/invoices/1', query + '&signature=00', 'invalid'],
		['two expiries', '/invoices/1', 'expires=9999999999&' + query, 'invalid'],
		['a signature that is not hex', '/invoices/1', query.all_before('signature=') +
			'signature=zz', 'invalid'],
	]
	for c in cases {
		assert verifies(ctx, c[1], c[2]) == c[3], c[0]
	}

	later := signer(at: 1_900_000_000 + 3601)
	assert verifies(later, '/invoices/1', query) == 'expired'
}

fn test_verify_ignores_listed_parameters_but_never_the_expiry() {
	ctx := signer(ignore: ['utm_source', 'expires'])
	signed := temporary_signed_route(ctx, 'invoices', time.hour, {
		'invoice': '1'
	})!
	query := query_of(signed)

	assert verifies(ctx, '/invoices/1', query + '&utm_source=mail') == 'ok'
	assert verifies(ctx, '/invoices/1', query + '&ref=home') == 'invalid'
	assert verifies(ctx, '/invoices/1', query + '&ref=home&utm_source=mail', 'ref') == 'ok'

	changed := query.replace_once('expires=1900003600', 'expires=9999999999')
	assert verifies(ctx, '/invoices/1', changed) == 'invalid'
}

fn test_signed_urls_reserve_their_own_parameters() {
	ctx := signer()
	signed_route(ctx, 'invoices', {
		'invoice': '1'
		'expires': '2026-12-01'
	}) or { assert err.msg().contains('"expires" is reserved'), err.msg() }
	temporary_signed_route(ctx, 'invoices', time.hour, {
		'invoice': '1'
		'expires': '0'
	}) or { assert err.msg().contains('"expires" is reserved'), err.msg() }
	signed_route(ctx, 'invoices', {
		'invoice':   '1'
		'signature': 'abc'
	}) or {
		assert err.msg() == 'urls: route "invoices": "signature" is reserved in signed URLs, so rename the parameter'
		return
	}
	assert false, 'signed a URL with a signature parameter'
}

fn test_signing_needs_a_key() {
	ctx := signer(key: '')
	signed_route(ctx, 'invoices', {
		'invoice': '1'
	}) or {
		assert err.msg() == crypt.error_missing_key
		return
	}
	assert false, 'signed without a key'
}

fn test_previous_keys_verify_but_never_sign() {
	old := signer()
	signed := signed_route(old, 'invoices', {
		'invoice': '1'
	})!
	rotated := signer(key: 'base64:bmV3', previous_keys: [signing_key])

	assert verifies(rotated, '/invoices/1', query_of(signed)) == 'ok'
	assert signed_route(rotated, 'invoices', {
		'invoice': '1'
	})! != signed
}

fn test_signed_urls_verify_from_another_form_of_their_root() {
	ctx := signer(root: 'https://localhost:443/')
	link := signed_route(ctx, 'home', {})!
	assert link.starts_with('https://localhost?signature='), link
	assert verifies(signer(root: 'HTTPS://LOCALHOST'), '/', query_of(link)) == 'ok'
	assert verifies(signer(root: 'https://localhost:8443'), '/', query_of(link)) == 'invalid'
}
