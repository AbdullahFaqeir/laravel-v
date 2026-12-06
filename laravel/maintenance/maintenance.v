// Module maintenance reads and writes the file that puts an application
// down for maintenance, storage/framework/down, and signs the cookie that
// lets a visitor with the secret through, after the Go port's
// internal/maintenance. Both use Laravel Classic's formats, so either
// framework's down command can take the other's application down.
module maintenance

import crypto.hmac
import crypto.sha256
import encoding.base64
import os
import rand
import time
import x.json2
import laravel.cookie

// cookie_name is the name of the cookie that gets past maintenance mode.
pub const cookie_name = 'laravel_maintenance'

// bypass_lifetime is how long the bypass cookie lets its visitor through.
pub const bypass_lifetime = 12 * time.hour

// Mode is what the down command was told, as the down file holds it.
pub struct Mode {
pub mut:
	// except are the paths that keep answering, such as webhooks/*.
	except []string
	// redirect is the path every other request is sent to.
	redirect string
	// retry is the Retry-After header's value, in seconds.
	retry int
	// refresh is the Refresh header's value, in seconds.
	refresh int
	// secret is the path that sets the bypass cookie.
	secret string
	// status is the answer's status; 0 means 503.
	status int
	// template is prerendered HTML answered in place of the error page.
	template string
}

// path returns the down file's path in the storage directory.
pub fn path(storage string) string {
	return os.join_path(storage, 'framework', 'down')
}

// read returns the mode in the down file at file, or none when there is
// no file. A file that doesn't parse still means down, with the
// defaults, and the error that read returns with it.
pub fn read(file string) ?(Mode, ?IError) {
	if !os.exists(file) {
		return none
	}
	data := os.read_file(file) or { return Mode{}, err }
	parsed := json2.decode[json2.Any](data) or { return Mode{}, err }
	if parsed !is map[string]json2.Any {
		return Mode{}, error('maintenance: the down file holds no JSON object')
	}
	fields := parsed.as_map()
	mut mode := Mode{}
	if except := fields['except'] {
		if except is []json2.Any {
			for p in except {
				if p is string {
					mode.except << p
				}
			}
		}
	}
	mode.redirect = text(fields, 'redirect')
	mode.retry = number(fields, 'retry')
	mode.refresh = number(fields, 'refresh')
	mode.secret = text(fields, 'secret')
	mode.status = number(fields, 'status')
	mode.template = text(fields, 'template')
	return mode, none
}

fn text(fields map[string]json2.Any, name string) string {
	if value := fields[name] {
		if value is string {
			return value
		}
	}
	return ''
}

fn number(fields map[string]json2.Any, name string) int {
	if value := fields[name] {
		match value {
			i64 { return int(value) }
			int { return value }
			f64 { return int(value) }
			else {}
		}
	}
	return 0
}

// json writes the mode as the down file holds it: except always, and the
// other fields when they're set.
pub fn (m Mode) json() string {
	mut out := map[string]json2.Any{}
	out['except'] = json2.Any(m.except.map(json2.Any(it)))
	if m.redirect != '' {
		out['redirect'] = m.redirect
	}
	if m.retry != 0 {
		out['retry'] = m.retry
	}
	if m.refresh != 0 {
		out['refresh'] = m.refresh
	}
	if m.secret != '' {
		out['secret'] = m.secret
	}
	if m.status != 0 {
		out['status'] = m.status
	}
	if m.template != '' {
		out['template'] = m.template
	}
	return json2.encode(out)
}

// write puts mode in the down file at file, making its directory. The
// file appears whole, so a request never reads half of it.
pub fn write(file string, mode Mode) ! {
	os.mkdir_all(os.dir(file))!
	temporary := file + '.' + rand.hex(16)
	os.write_file(temporary, mode.json()) or {
		os.rm(temporary) or {}
		return err
	}
	os.rename(temporary, file) or {
		os.rm(temporary) or {}
		return err
	}
}

// bypass_cookie returns the cookie that lets its visitor through until
// expires, signed with secret.
pub fn bypass_cookie(secret string, expires time.Time) cookie.Cookie {
	payload := '{"expires_at":${expires.unix()},"mac":"${mac(secret, expires.unix())}"}'
	return cookie.Cookie{
		name:      cookie_name
		value:     base64.encode(payload.bytes())
		path:      '/'
		expires:   expires
		http_only: true
		same_site: .lax
	}
}

// valid_bypass reports whether value is a bypass cookie signed with
// secret that hasn't expired at now.
pub fn valid_bypass(value string, secret string, now time.Time) bool {
	decoded := base64.decode(value)
	if decoded.len == 0 {
		return false
	}
	parsed := json2.decode[json2.Any](decoded.bytestr()) or { return false }
	if parsed !is map[string]json2.Any {
		return false
	}
	fields := parsed.as_map()
	mut expires_at := i64(0)
	if v := fields['expires_at'] {
		match v {
			i64 { expires_at = v }
			int { expires_at = v }
			f64 { expires_at = i64(v) }
			else { return false }
		}
	} else {
		return false
	}
	signed := hmac.equal(mac(secret, expires_at).bytes(), text(fields, 'mac').bytes())
	return signed && expires_at >= now.unix()
}

fn mac(secret string, expires i64) string {
	return hmac.new(secret.bytes(), expires.str().bytes(), sha256.sum, sha256.block_size).hex()
}
