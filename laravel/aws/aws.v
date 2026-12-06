// Module aws signs requests to AWS services, and finds the credentials
// that sign them as the AWS SDKs do. It ports the Go port's internal/aws:
// S3 disks, the SES mailer and the SQS queue share it.
//
// A client whose configuration has keys signs with them. One without uses
// default_chain, which looks in the environment, the shared config and
// credentials files, a web identity token, the ECS container endpoint and
// the EC2 instance metadata service, in that order:
//
//	signer := aws.Signer{credentials: aws.credentials_for(keys), region: 'us-east-1', service: 'ses'}
//	signer.sign(ctx, mut req, aws.payload_hash(body))!
module aws

import context
import sync
import time
import laravel.config

// Credentials sign requests to AWS.
pub struct Credentials {
pub:
	access_key_id     string
	secret_access_key string
	// session_token comes with temporary credentials.
	session_token string
	// expires is when temporary credentials stop working; the zero time is
	// never.
	expires time.Time
}

// Provider finds credentials. retrieve may be called from many threads at
// once.
pub interface Provider {
mut:
	retrieve(ctx context.Context) !Credentials
}

// Static is a provider that always returns the same credentials.
pub struct Static {
pub:
	credentials Credentials
}

pub fn (mut s Static) retrieve(_ context.Context) !Credentials {
	return s.credentials
}

// credentials_for returns keys that have an access key ID and a secret, as
// a client's configuration gives them, and a new default_chain otherwise.
pub fn credentials_for(keys config.AWSCredentials) Provider {
	if keys.access_key_id != '' && keys.secret_access_key != '' {
		return Provider(&Static{
			credentials: Credentials{
				access_key_id:     keys.access_key_id
				secret_access_key: keys.secret_access_key
				session_token:     keys.session_token
			}
		})
	}
	return default_chain()
}

// refresh_window is how long before they expire cached credentials are
// fetched again; ones that haven't expired keep signing meanwhile.
const refresh_window = 5 * time.minute

// default_lifetime is how long credentials that don't expire, such as a
// profile's keys, are kept before they're read again.
const default_lifetime = 15 * time.minute

// fetch_timeout bounds a fetch, which no caller's cancellation stops.
const fetch_timeout = time.minute

// is_zero tells whether t is the zero time.
fn is_zero(t time.Time) bool {
	return t.year == 0 && t.month == 0 && t.day == 0
}

// Cache keeps a provider's credentials until shortly before they expire,
// and fetches them once for every caller that needs them at the same
// time. A caller that stops waiting doesn't stop the fetch, and the next
// caller after a failed fetch tries again.
@[heap]
struct Cache {
mut:
	provider Provider
	now      fn () time.Time = unsafe { nil }
	mu       &sync.Mutex     = sync.new_mutex()
	current  Credentials
	// expires is when current stops working; zero before the first fetch
	// succeeds.
	expires time.Time
	pending ?&Fetch
}

@[heap]
struct Fetch {
mut:
	done        chan bool
	credentials Credentials
	err         ?IError
}

fn new_cache(provider Provider, now fn () time.Time) &Cache {
	return &Cache{
		provider: provider
		now:      now
	}
}

fn (mut c Cache) retrieve(ctx context.Context) !Credentials {
	c.mu.lock()
	now := c.now()
	current := c.current
	usable := !is_zero(c.expires) && now < c.expires
	if usable && now.add(refresh_window) < c.expires {
		c.mu.unlock()
		return current
	}
	mut f := &Fetch{
		done: chan bool{}
	}
	if pending := c.pending {
		f = pending
	} else {
		c.pending = f
		spawn c.fetch(mut f)
	}
	c.mu.unlock()
	if usable {
		return current
	}
	mut cx := ctx
	done := cx.done()
	select {
		_ := <-f.done {
			if failed := f.err {
				return failed
			}
			return f.credentials
		}
		_ := <-done {
			return cx.err()
		}
	}
	return error('aws: no credentials')
}

fn (mut c Cache) fetch(mut f Fetch) {
	mut background := context.background()
	ctx, cancel := context.with_timeout(mut background, fetch_timeout)
	defer {
		cancel()
	}
	mut fetched := Credentials{}
	if got := c.provider.retrieve(ctx) {
		fetched = got
	} else {
		f.err = err
	}
	credentials := fetched
	c.mu.lock()
	if f.err == none {
		f.credentials = credentials
		c.current = credentials
		c.expires = credentials.expires
		if is_zero(c.expires) {
			c.expires = c.now().add(default_lifetime)
		}
	}
	c.pending = none
	c.mu.unlock()
	f.done.close()
}
