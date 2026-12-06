module aws

import context
import os
import sync
import time
import laravel.httpclient

// region returns a function that tells the region requests go to: the one
// configured, unless it's empty, or else the region the AWS SDKs find,
// from
//
// 1. AWS_REGION, or AWS_DEFAULT_REGION.
// 2. The region of the profile AWS_PROFILE names, or of the default one,
//    in the shared config and credentials files.
// 3. The EC2 instance metadata service, unless AWS_EC2_METADATA_DISABLED is
//    true or endpoint is set.
//
// and us-east-1 when none has one. A client with an endpoint of its own,
// such as Cloudflare R2, MinIO or a local emulator, isn't on AWS, so it
// never asks the metadata service. The region is looked up the first time
// the function is called. When the metadata service fails, such as with a
// timeout, the function says us-east-1 and asks again a minute later; a
// host with no metadata service, which refuses the connection, isn't asked
// again.
pub fn region(configured string, endpoint string) fn () string {
	if configured != '' {
		return fn [configured] () string {
			return configured
		}
	}
	mut cache := &RegionCache{
		env:     system_environment()
		off_aws: endpoint != ''
	}
	return fn [mut cache] () string {
		return cache.get()
	}
}

// region_timeout bounds asking the metadata service for the region.
const region_timeout = 5 * time.second

// region_retry is how long a failed lookup's us-east-1 is kept before the
// metadata service is asked again.
const region_retry = time.minute

// RegionCache keeps the region it found, and keeps us-east-1 after a
// failed lookup only until region_retry has passed.
@[heap]
struct RegionCache {
	env Environment
	// off_aws is true for a client with an endpoint of its own, which
	// never asks the metadata service.
	off_aws bool
mut:
	mu       &sync.Mutex = sync.new_mutex()
	region   string
	final    bool
	retry_at time.Time
}

// get holds the lock while it asks, so callers at the same time share one
// lookup.
fn (mut c RegionCache) get() string {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if c.final || (c.region != '' && c.env.now() < c.retry_at) {
		return c.region
	}
	mut background := context.background()
	ctx, cancel := context.with_timeout(mut background, region_timeout)
	defer {
		cancel()
	}
	region, final := c.env.find_region(ctx, c.off_aws)
	c.region = region
	c.final = final
	c.retry_at = c.env.now().add(region_retry)
	return c.region
}

// find_region returns the region, and whether it's final. A region from
// the environment, a profile or the metadata service is final, and so is
// us-east-1 on a host with no metadata service; us-east-1 after the
// metadata service failed in another way isn't. With off_aws the metadata
// service isn't asked, and us-east-1 is final.
fn (e Environment) find_region(ctx context.Context, off_aws bool) (string, bool) {
	from_env := e.region()
	if from_env != '' {
		return from_env, true
	}
	if p := e.load_profiles() {
		mut name := e.getenv('AWS_PROFILE')
		if name == '' {
			name = 'default'
		}
		if profile := p.profiles[name] {
			if r := profile['region'] {
				if r != '' {
					return r, true
				}
			}
		}
	}
	if off_aws || e.metadata_disabled() {
		return 'us-east-1', true
	}
	session := e.metadata(ctx) or {
		if err is NotLoaded {
			if cause := err.cause {
				return 'us-east-1', unreachable(cause)
			}
		}
		return 'us-east-1', false
	}
	if found := session.read(ctx, 'placement/region') {
		text := found.bytestr().trim_space()
		if text != '' {
			return text, true
		}
	}
	return 'us-east-1', false
}

// unreachable tells whether a request failed because nothing listens at
// its address: a refused connection, or an unreachable host or network.
fn unreachable(err IError) bool {
	mut cause := err
	if err is httpclient.ConnectionError {
		cause = err.cause
	}
	return cause.code() in [111, 113, 101]
}

fn read_file(path string) !string {
	return os.read_file(path)
}
