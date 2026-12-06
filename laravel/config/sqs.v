module config

import x.json2

// SQS configures the Amazon SQS queues of an sqs or cloud connection. A
// queue's URL is the prefix, the queue's name and the suffix; with no
// prefix, SQS is asked for the URL by name. A queue named by a URL is that
// URL.
pub struct SQS {
pub mut:
	// region is the AWS region, from AWS_DEFAULT_REGION. Empty, the driver
	// finds it as the AWS SDKs do (AWS_REGION, the profile), or us-east-1.
	region string
	// prefix is the URL up to the queue's name, such as
	// https://sqs.us-east-1.amazonaws.com/123456789012, from SQS_PREFIX.
	prefix string
	// suffix ends each queue's name (before .fifo on a FIFO queue), such as
	// -production, from SQS_SUFFIX.
	suffix string
	// endpoint replaces the region's SQS endpoint, such as an emulator's,
	// from AWS_ENDPOINT_URL_SQS.
	endpoint string
	// credentials are keys to sign with; empty, the driver finds them as the
	// AWS SDKs do, such as an IAM role's.
	credentials AWSCredentials
	// overflow keeps a job's payload too large for a message in the cache,
	// from SQS_OVERFLOW_ENABLED; otherwise dispatching it is an error. The
	// cloud connection reads it from Laravel Cloud's description, or
	// CLOUD_QUEUE_OVERFLOW_ENABLED.
	overflow bool
	// overflow_always keeps every payload in the cache.
	overflow_always bool
	// overflow_store names the cache store that keeps the payloads, from
	// SQS_OVERFLOW_STORE, or CLOUD_QUEUE_OVERFLOW_STORE on the cloud
	// connection; the default store when it's empty.
	overflow_store string
}

// Cloud configures a cloud connection's Laravel Cloud agent and event
// socket.
pub struct Cloud {
pub mut:
	// agent is the Unix socket path of Laravel Cloud's queue agent, which
	// hands a worker of one queue its jobs; empty, the worker asks SQS.
	agent string
	// events is where workers report their jobs' progress and failures,
	// such as unix:///tmp/cloud-init.sock or tcp://127.0.0.1:9000, from
	// LARAVEL_CLOUD_LOG_SOCKET.
	events string
}

fn sqs_from_env(mut env Env) SQS {
	return SQS{
		region:         env.string('AWS_DEFAULT_REGION', '')
		prefix:         env.string('SQS_PREFIX', '')
		suffix:         env.string('SQS_SUFFIX', '')
		endpoint:       env.string('AWS_ENDPOINT_URL_SQS', '')
		credentials:    aws_credentials_from_env(env)
		overflow:       env.bool('SQS_OVERFLOW_ENABLED', false)
		overflow_store: env.string('SQS_OVERFLOW_STORE', '')
	}
}

// cloud_queues adds the cloud connection Laravel Cloud describes in
// LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG.
fn cloud_queues(mut env Env, mut queue Queue) {
	managed := env.string('LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG', '')
	if managed == '' {
		return
	}
	// The description holds credentials, so the problem doesn't quote it.
	mut cloud := cloud_from_json(managed) or {
		env.record('LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG', "config: LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG isn't Laravel Cloud's JSON description of managed queues")
		return
	}
	cloud.cloud.events = env.string('LARAVEL_CLOUD_LOG_SOCKET', cloud.cloud.events)
	if !cloud.sqs.overflow && env.bool('CLOUD_QUEUE_OVERFLOW_ENABLED', false) {
		cloud.sqs.overflow = true
		cloud.sqs.overflow_always = env.bool('CLOUD_QUEUE_OVERFLOW_ALWAYS', false)
		cloud.sqs.overflow_store = env.string('CLOUD_QUEUE_OVERFLOW_STORE', '')
	}
	queue.connections['cloud'] = cloud
}

// cloud_from_json reads Laravel Cloud's description of an application's
// managed queues into the cloud connection.
pub fn cloud_from_json(managed string) !QueueConnection {
	described := json2.decode[json2.Any](managed)!
	if described !is map[string]json2.Any && described !is json2.Null {
		return error('not an object')
	}
	root := described.as_map()
	c := member(root, 'connection')
	overflow := member(c, 'overflow')
	agent := member(root, 'agent')
	enabled := flag(overflow, 'enabled')
	mut cloud := QueueConnection{
		driver: 'cloud'
		queue:  or_default(word(c, 'queue'), 'default')
		sqs:    SQS{
			region:          or_default(word(c, 'region'), 'us-east-1')
			prefix:          word(c, 'prefix')
			suffix:          word(c, 'suffix')
			overflow:        enabled
			overflow_always: enabled && flag(overflow, 'always')
			overflow_store:  word(overflow, 'store')
		}
		cloud:  Cloud{
			events: 'unix:///tmp/cloud-init.sock'
		}
	}
	key, secret := word(c, 'key'), word(c, 'secret')
	if key != '' && secret != '' {
		cloud.sqs.credentials = AWSCredentials{
			access_key_id:     key
			secret_access_key: secret
			session_token:     word(c, 'token')
		}
	}
	if flag(agent, 'enabled') {
		cloud.cloud.agent = or_default(word(agent, 'socket'), '/tmp/cloud-agent.sock')
	}
	return cloud
}

fn member(m map[string]json2.Any, key string) map[string]json2.Any {
	v := m[key] or { return map[string]json2.Any{} }
	return v.as_map()
}

fn word(m map[string]json2.Any, key string) string {
	v := m[key] or { return '' }
	if v is string {
		return v
	}
	return ''
}

fn flag(m map[string]json2.Any, key string) bool {
	v := m[key] or { return false }
	if v is bool {
		return v
	}
	return false
}

fn or_default(value string, fallback string) string {
	return if value != '' { value } else { fallback }
}
