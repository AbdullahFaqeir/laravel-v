module aws

import context
import crypto.hmac
import crypto.sha256
import encoding.hex
import time
import laravel.httpclient

// unsigned_payload stands in for the hash of a body that isn't signed, so
// it streams without being read twice. Only S3 takes it.
pub const unsigned_payload = 'UNSIGNED-PAYLOAD'

// payload_hash returns the hash of a body that a signature covers.
pub fn payload_hash(body []u8) string {
	return sha256.sum(body).hex()
}

// Signer signs requests to one AWS service in one region with Signature
// Version 4.
pub struct Signer {
pub mut:
	credentials Provider
pub:
	// region is where the requests go, such as us-east-1.
	region string
	// service is the service's signing name, such as s3, ses or sqs.
	service string
}

// sign adds the Authorization header to a request, signing its host, its
// Content-Type, its x-amz-* headers, its query, and a body whose hash is
// hash: payload_hash of the body, or unsigned_payload on S3.
pub fn (mut s Signer) sign(ctx context.Context, mut req httpclient.Request, hash string) ! {
	credentials := s.credentials.retrieve(ctx)!
	s.sign_at(credentials, mut req, hash, time.utc())
}

// sign_with signs a request with credentials already retrieved, as sign
// does, for a hook that can't wait for them.
pub fn (s Signer) sign_with(credentials Credentials, mut req httpclient.Request, hash string) {
	s.sign_at(credentials, mut req, hash, time.utc())
}

fn stamp_of(now time.Time) string {
	u := time.unix(now.unix())
	return '${u.year:04}${u.month:02}${u.day:02}T${u.hour:02}${u.minute:02}${u.second:02}Z'
}

fn (s Signer) sign_at(credentials Credentials, mut req httpclient.Request, hash string, now time.Time) {
	stamp := stamp_of(now)
	req.header.set('X-Amz-Date', stamp)
	if s.service == 's3' {
		req.header.set('X-Amz-Content-Sha256', hash)
	}
	if credentials.session_token != '' {
		req.header.set('X-Amz-Security-Token', credentials.session_token)
	}
	mut headers := map[string]string{}
	headers['host'] = req.host()
	for name, values in map[string][]string(req.header) {
		lower := name.to_lower()
		if lower.starts_with('x-amz-') || lower == 'content-type' {
			headers[lower] = values.join(',')
		}
	}
	mut names := headers.keys()
	names.sort()
	mut canonical := ''
	for name in names {
		canonical += name + ':' + (headers[name] or { '' }).fields().join(' ') + '\n'
	}
	signed := names.join(';')
	path, query := split_url(req.url)
	request := [req.method, path, canonical_query(httpclient.parse_query(query)), canonical,
		signed, hash].join('\n')
	scope := s.scope(stamp)
	req.header.set('Authorization', 'AWS4-HMAC-SHA256 Credential=' + credentials.access_key_id +
		'/' + scope + ', SignedHeaders=' + signed + ', Signature=' +
		s.signature(credentials, stamp, scope, request))
}

// split_url returns a URL's path as it's sent, or / for none, and its raw
// query.
fn split_url(url string) (string, string) {
	mut rest := url.all_before('#')
	if i := rest.index('://') {
		rest = rest[i + 3..]
		slash := rest.index_any('/?')
		rest = if slash >= 0 { rest[slash..] } else { '' }
	}
	path := rest.all_before('?')
	query := if rest.contains('?') { rest.all_after('?') } else { '' }
	return if path == '' { '/' } else { path }, query
}

// presign returns link with a signature in its query that lets anyone send
// method to it until lifetime has passed, without a body hash, as S3's
// presigned URLs work.
pub fn (mut s Signer) presign(ctx context.Context, method string, link string, lifetime time.Duration) !string {
	credentials := s.credentials.retrieve(ctx)!
	return s.presign_at(credentials, method, link, lifetime, time.utc())
}

fn (s Signer) presign_at(credentials Credentials, method string, link string, lifetime time.Duration, now time.Time) string {
	stamp := stamp_of(now)
	scope := s.scope(stamp)
	path, raw_query := split_url(link)
	mut query := httpclient.parse_query(raw_query)
	query['X-Amz-Algorithm'] = ['AWS4-HMAC-SHA256']
	query['X-Amz-Credential'] = [credentials.access_key_id + '/' + scope]
	query['X-Amz-Date'] = [stamp]
	query['X-Amz-Expires'] = [(i64(lifetime) / i64(time.second)).str()]
	query['X-Amz-SignedHeaders'] = ['host']
	if credentials.session_token != '' {
		query['X-Amz-Security-Token'] = [credentials.session_token]
	}
	canonical := canonical_query(query)
	host := link.all_after('://').all_before('/').all_before('?')
	request := [method, path, canonical, 'host:' + host + '\n', 'host', unsigned_payload].join('\n')
	base := link.all_before('#').all_before('?')
	return base + '?' + canonical + '&X-Amz-Signature=' + s.signature(credentials, stamp, scope, request)
}

fn (s Signer) scope(stamp string) string {
	return stamp[..8] + '/' + s.region + '/' + s.service + '/aws4_request'
}

fn (s Signer) signature(credentials Credentials, stamp string, scope string, request string) string {
	to_sign := 'AWS4-HMAC-SHA256\n' + stamp + '\n' + scope + '\n' + payload_hash(request.bytes())
	mut key := hmac_sha256(('AWS4' + credentials.secret_access_key).bytes(), stamp[..8])
	for part in [s.region, s.service, 'aws4_request'] {
		key = hmac_sha256(key, part)
	}
	return hex.encode(hmac_sha256(key, to_sign))
}

fn hmac_sha256(key []u8, data string) []u8 {
	return hmac.new(key, data.bytes(), sha256.sum, sha256.block_size)
}

// canonical_query sorts a query by name, then value, and escapes it as
// SigV4 does, for a request's query string, so the request sends what
// sign signs.
pub fn canonical_query(query httpclient.Values) string {
	mut names := map[string][]string(query).keys()
	names.sort()
	mut pairs := []string{}
	for name in names {
		mut list := (query[name] or { []string{} }).clone()
		list.sort()
		for value in list {
			pairs << escape(name, false) + '=' + escape(value, false)
		}
	}
	return pairs.join('&')
}

// escape escapes every byte but the unreserved characters, as SigV4 needs,
// keeping slashes when path is true. Build a request's path and query with
// it, so the request sends what was signed.
pub fn escape(value string, path bool) string {
	mut out := []u8{cap: value.len}
	hex_digits := '0123456789ABCDEF'
	for b in value.bytes() {
		if (b >= `A` && b <= `Z`) || (b >= `a` && b <= `z`) || (b >= `0` && b <= `9`)
			|| b in [`-`, `.`, `_`, `~`] || (path && b == `/`) {
			out << b
		} else {
			out << `%`
			out << hex_digits[b >> 4]
			out << hex_digits[b & 15]
		}
	}
	return out.bytestr()
}
