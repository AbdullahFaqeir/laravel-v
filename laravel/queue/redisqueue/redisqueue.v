// Module redisqueue is a queue driver that keeps jobs in Redis, as the Go
// port's redisqueue: each queue's keys share a hash tag, so a cluster keeps
// them on one node, and Lua scripts move a job between them at once.
module redisqueue

import context
import crypto.rand
import json2
import time
import laravel.date
import laravel.queue
import laravel.redis

// bulk_jobs is how many jobs one script queues together.
const bulk_jobs = 1000

// block_slack is how much longer than block_for a worker waits for Redis's
// answer to BLPOP.
const block_slack = 5 * time.second

const keys = "
local available, delayed, reserved = KEYS[1], KEYS[2], KEYS[3]
local payloads, attempts, notify = KEYS[4], KEYS[5], KEYS[6]
"

const push_script = redis.new_script(keys + "
redis.call('hset', payloads, ARGV[1], ARGV[2])
if ARGV[3] then
	redis.call('zadd', delayed, ARGV[3], ARGV[1])
else
	redis.call('rpush', available, ARGV[1])
	redis.call('rpush', notify, 1)
end
")

const bulk_script = redis.new_script(keys + "
for i = 1, #ARGV, 2 do
	redis.call('hset', payloads, ARGV[i], ARGV[i + 1])
	redis.call('rpush', available, ARGV[i])
	redis.call('rpush', notify, 1)
end
")

const sizes_script = redis.new_script(keys + "
local due = redis.call('zcount', delayed, '-inf', ARGV[1])
local lapsed = redis.call('zcount', reserved, '-inf', ARGV[1])
local first = redis.call('lindex', available, 0)
return {
	redis.call('llen', available) + due + lapsed,
	redis.call('zcard', delayed) - due,
	redis.call('zcard', reserved) - lapsed,
	first and redis.call('hget', payloads, first) or false,
}
")

const reserve_script = redis.new_script(keys + "
local due = redis.call('zrangebyscore', delayed, '-inf', ARGV[1], 'limit', 0, 100)
if #due > 0 then
	redis.call('zremrangebyrank', delayed, 0, #due - 1)
	for _, id in ipairs(due) do
		redis.call('rpush', available, id)
		redis.call('rpush', notify, 1)
	end
end

local id = redis.call('zrangebyscore', reserved, '-inf', ARGV[1], 'limit', 0, 1)[1]
if not id then
	id = redis.call('lpop', available)
	if not id then
		redis.call('del', notify)
		return false
	end
	if ARGV[3] ~= '1' then
		redis.call('lpop', notify)
	end
end

redis.call('zadd', reserved, ARGV[2], id)
return {id, redis.call('hincrby', attempts, id, 1), redis.call('hget', payloads, id)}
")

const owned = "
if redis.call('hget', attempts, ARGV[1]) ~= ARGV[2] or not redis.call('zscore', reserved, ARGV[1]) then
	return 0
end
"

const renew_script = redis.new_script(keys + owned + "
redis.call('zadd', reserved, ARGV[3], ARGV[1])
return 1
")

const remove_script = redis.new_script(keys + owned + "
redis.call('zrem', reserved, ARGV[1])
redis.call('hdel', payloads, ARGV[1])
redis.call('hdel', attempts, ARGV[1])
return 1
")

const release_script = redis.new_script(keys + owned + "
redis.call('zrem', reserved, ARGV[1])
if ARGV[3] then
	redis.call('zadd', delayed, ARGV[3], ARGV[1])
else
	redis.call('rpush', available, ARGV[1])
	redis.call('rpush', notify, 1)
end
return 1
")

const clear_script = redis.new_script(keys + "
local count = redis.call('llen', available) + redis.call('zcard', delayed) + redis.call('zcard', reserved)
redis.call('del', available, delayed, reserved, payloads, attempts, notify)
return count
")

// Driver keeps jobs in Redis. A worker that finds no job waits up to
// block_for on Redis for one to be pushed; zero looks again at once.
@[heap]
pub struct Driver {
	block_for time.Duration
mut:
	client &redis.Client
}

// new returns a driver of jobs in client.
pub fn new(client &redis.Client, block_for time.Duration) &Driver {
	return &Driver{
		client:    client
		block_for: block_for
	}
}

pub fn (mut d Driver) push(ctx context.Context, name string, payload string, after time.Duration) ! {
	mut args := [random_text(), payload]
	if after > 0 {
		args << unix_milli(ctx, after)
	}
	push_script.run(ctx, mut d.client, keys_of(name), ...args)!
}

pub fn (mut d Driver) push_bulk(ctx context.Context, name string, payloads []string) ! {
	mut start := 0
	for start < payloads.len {
		end := if start + bulk_jobs < payloads.len { start + bulk_jobs } else { payloads.len }
		mut args := []string{cap: 2 * (end - start)}
		for payload in payloads[start..end] {
			args << random_text()
			args << payload
		}
		bulk_script.run(ctx, mut d.client, keys_of(name), ...args)!
		start = end
	}
}

pub fn (mut d Driver) reserve(ctx context.Context, queues []string) !(queue.Reserved, bool) {
	if queues.len == 0 {
		return queue.no_job()
	}
	job, found := d.take(ctx, queues, '')!
	if found || d.block_for <= 0 {
		return job, found
	}
	notify := d.wait(ctx, queues)!
	if notify == '' {
		return queue.no_job()
	}
	return d.take(ctx, queues, notify)
}

fn (mut d Driver) take(ctx context.Context, queues []string, waited string) !(queue.Reserved, bool) {
	for name in queues {
		popped := if key(name, ':notify') == waited { '1' } else { '0' }
		reply := reserve_script.run(ctx, mut d.client, keys_of(name), unix_milli(ctx,
			0), unix_milli(ctx, queue.lease), popped)!
		if reply is redis.Null {
			continue
		}
		reserved := reply.list()!
		return queue.Reserved(&Job{
			driver:      d
			queue_name:  name
			id:          reserved[0].text() or { '' }
			attempts_of: int(reserved[1].int() or { 0 })
			payload_of:  reserved[2].text() or { '' }
		}), true
	}
	return queue.no_job()
}

// wait blocks on the queues' notify lists for a pushed job, and returns
// the list a token came from, or '' when none came.
fn (mut d Driver) wait(ctx context.Context, queues []string) !string {
	notify := queues.map(key(it, ':notify'))
	mut parent := ctx
	waiting, cancel := context.with_timeout(mut parent, d.block_for + block_slack)
	defer {
		cancel()
	}
	list, _ := d.client.blpop(waiting, d.block_for, ...notify) or {
		if err is redis.NilReply {
			return ''
		}
		mut c := ctx
		mut w := waiting
		if c.err() is none && w.err() !is none {
			return error("redisqueue: Redis didn't answer BLPOP within ${d.block_for + block_slack}: ${err.msg()}")
		}
		return err
	}
	return list
}

pub fn (mut d Driver) clear(ctx context.Context, name string) !i64 {
	return clear_script.run(ctx, mut d.client, keys_of(name))!.int()
}

pub fn (mut d Driver) sizes(ctx context.Context, name string) !queue.Sizes {
	counts := sizes_script.run(ctx, mut d.client, keys_of(name), unix_milli(ctx, 0))!.list()!
	mut oldest := ?time.Time(none)
	if counts[3] is string {
		payload := counts[3] as string
		decoded := json2.decode[json2.Any](payload) or { json2.Any(json2.null) }
		if decoded is map[string]json2.Any {
			at := (decoded['dispatched_at'] or { json2.Any(0) }).i64()
			if at > 0 {
				oldest = time.unix(at)
			}
		}
	}
	return queue.Sizes{
		pending:        counts[0].int() or { 0 }
		delayed:        counts[1].int() or { 0 }
		reserved:       counts[2].int() or { 0 }
		oldest_pending: oldest
	}
}

// Job is a reserved job: its queue, its ID and attempts, which its
// reservation is checked against, and its payload.
@[heap]
struct Job {
mut:
	driver      &Driver
	queue_name  string
	id          string
	attempts_of int
	payload_of  string
}

fn (j &Job) queue() string {
	return j.queue_name
}

fn (j &Job) payload() string {
	return j.payload_of
}

fn (j &Job) attempts() int {
	return j.attempts_of
}

fn (mut j Job) renew(ctx context.Context) !bool {
	return j.run(ctx, renew_script, unix_milli(ctx, queue.lease))
}

fn (mut j Job) delete(ctx context.Context) !bool {
	return j.run(ctx, remove_script)
}

fn (mut j Job) release(ctx context.Context, after time.Duration) !bool {
	if after > 0 {
		return j.run(ctx, release_script, unix_milli(ctx, after))
	}
	return j.run(ctx, release_script)
}

fn (mut j Job) run(ctx context.Context, script redis.Script, extra ...string) !bool {
	mut args := [j.id, j.attempts_of.str()]
	args << extra
	return script.run(ctx, mut j.driver.client, keys_of(j.queue_name), ...args)!.int()! == 1
}

fn keys_of(name string) []string {
	return [key(name, ''), key(name, ':delayed'), key(name, ':reserved'),
		key(name, ':payloads'), key(name, ':attempts'), key(name, ':notify')]
}

// key is a queue's key: queues:{name}, whose hash tag keeps a queue's keys
// on one cluster node.
fn key(name string, suffix string) string {
	return 'queues:{' + name + '}' + suffix
}

// unix_milli is the time d from now on the application's clock, in
// milliseconds, rounded up.
fn unix_milli(ctx context.Context, d time.Duration) string {
	return (date.now(ctx).unix_milli() + i64((d + time.millisecond - 1) / time.millisecond)).str()
}

// random_text is 26 random base32 characters, as Go's rand.Text.
fn random_text() string {
	alphabet := 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
	bytes := rand.bytes(26) or { []u8{len: 26} }
	return bytes.map(alphabet[it % 32]).bytestr()
}

// messaging_system names the backend for the job's span.
fn (j &Job) messaging_system() string {
	return 'redis'
}
