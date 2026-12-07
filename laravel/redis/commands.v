module redis

import context
import math
import strconv
import laravel.numeric

// Hashes, lists, sets and sorted sets. Any other command runs through do.

// hset sets fields of the hash at key, given as field, value pairs, and
// returns how many fields it added.
pub fn (mut c Client) hset(ctx context.Context, key string, values map[string]string) !i64 {
	mut args := ['HSET', key]
	for field, value in values {
		args << [field, value]
	}
	return c.do(ctx, ...args)!.int()
}

// hget returns a field of the hash at key, or NilReply when it has none.
pub fn (mut c Client) hget(ctx context.Context, key string, field string) !string {
	return c.do(ctx, 'HGET', key, field)!.text()
}

// hget_all returns every field of the hash at key, or an empty map when
// there is no hash.
pub fn (mut c Client) hget_all(ctx context.Context, key string) !map[string]string {
	parts := c.do(ctx, 'HGETALL', key)!.strings()!
	mut fields := map[string]string{}
	for i := 0; i + 1 < parts.len; i += 2 {
		fields[parts[i]] = parts[i + 1]
	}
	return fields
}

// hdel deletes fields of the hash at key, and returns how many it deleted.
pub fn (mut c Client) hdel(ctx context.Context, key string, fields ...string) !i64 {
	mut args := ['HDEL', key]
	args << fields
	return c.do(ctx, ...args)!.int()
}

// hincr_by adds by to a field of the hash at key, and returns the total.
pub fn (mut c Client) hincr_by(ctx context.Context, key string, field string, by i64) !i64 {
	return c.do(ctx, 'HINCRBY', key, field, by.str())!.int()
}

// lpush puts values at the head of the list at key, and returns its length.
pub fn (mut c Client) lpush(ctx context.Context, key string, values ...string) !i64 {
	mut args := ['LPUSH', key]
	args << values
	return c.do(ctx, ...args)!.int()
}

// rpush puts values at the tail of the list at key, and returns its length.
pub fn (mut c Client) rpush(ctx context.Context, key string, values ...string) !i64 {
	mut args := ['RPUSH', key]
	args << values
	return c.do(ctx, ...args)!.int()
}

// lrange returns the list's values from start to stop, both included;
// negative indexes count from the end, so 0, -1 is the whole list.
pub fn (mut c Client) lrange(ctx context.Context, key string, start i64, stop i64) ![]string {
	return c.do(ctx, 'LRANGE', key, start.str(), stop.str())!.strings()
}

// llen returns the length of the list at key.
pub fn (mut c Client) llen(ctx context.Context, key string) !i64 {
	return c.do(ctx, 'LLEN', key)!.int()
}

// sadd adds members to the set at key, and returns how many were new.
pub fn (mut c Client) sadd(ctx context.Context, key string, members ...string) !i64 {
	mut args := ['SADD', key]
	args << members
	return c.do(ctx, ...args)!.int()
}

// srem removes members from the set at key, and returns how many it
// removed.
pub fn (mut c Client) srem(ctx context.Context, key string, members ...string) !i64 {
	mut args := ['SREM', key]
	args << members
	return c.do(ctx, ...args)!.int()
}

// smembers returns the members of the set at key.
pub fn (mut c Client) smembers(ctx context.Context, key string) ![]string {
	return c.do(ctx, 'SMEMBERS', key)!.strings()
}

// sis_member reports whether member is in the set at key.
pub fn (mut c Client) sis_member(ctx context.Context, key string, member string) !bool {
	return c.do(ctx, 'SISMEMBER', key, member)!.int()! == 1
}

// Z is a sorted set's member and its score.
pub struct Z {
pub:
	score  f64
	member string
}

// ZRangeBy is a range of scores, such as '-inf' to '(100' (excluding 100),
// and the page of members within it: count 0 is every member after
// offset.
@[params]
pub struct ZRangeBy {
pub:
	min    string = '-inf'
	max    string = '+inf'
	offset i64
	count  i64
}

// zadd adds members to the sorted set at key, or changes their scores, and
// returns how many were new. It takes a list where go-redis takes
// variadic members: V drops a method whose variadic parameter is a struct.
pub fn (mut c Client) zadd(ctx context.Context, key string, members []Z) !i64 {
	mut args := ['ZADD', key]
	for z in members {
		args << [score_text(z.score), z.member]
	}
	return c.do(ctx, ...args)!.int()
}

// zrem removes members from the sorted set at key, and returns how many it
// removed.
pub fn (mut c Client) zrem(ctx context.Context, key string, members ...string) !i64 {
	mut args := ['ZREM', key]
	args << members
	return c.do(ctx, ...args)!.int()
}

// zcard returns how many members the sorted set at key has.
pub fn (mut c Client) zcard(ctx context.Context, key string) !i64 {
	return c.do(ctx, 'ZCARD', key)!.int()
}

// zscore returns a member's score, or NilReply when it isn't in the set.
pub fn (mut c Client) zscore(ctx context.Context, key string, member string) !f64 {
	return parse_score(c.do(ctx, 'ZSCORE', key, member)!.text()!)
}

// zincr_by adds by to a member's score, and returns the new score.
pub fn (mut c Client) zincr_by(ctx context.Context, key string, by f64, member string) !f64 {
	return parse_score(c.do(ctx, 'ZINCRBY', key, score_text(by), member)!.text()!)
}

// zrange returns the members ranked start to stop, both included, from
// the lowest score.
pub fn (mut c Client) zrange(ctx context.Context, key string, start i64, stop i64) ![]string {
	return c.do(ctx, 'ZRANGE', key, start.str(), stop.str())!.strings()
}

// zrange_by_score returns the members whose scores are in the range, from
// the lowest score:
//
//	due := client.zrange_by_score(ctx, 'reminders', max: now.unix().str())!
pub fn (mut c Client) zrange_by_score(ctx context.Context, key string, by ZRangeBy) ![]string {
	return c.do(ctx, ...range_args('ZRANGEBYSCORE', key, by.min, by.max, by, false))!.strings()
}

// zrange_by_score_with_scores returns the members in the range with their
// scores.
pub fn (mut c Client) zrange_by_score_with_scores(ctx context.Context, key string, by ZRangeBy) ![]Z {
	return scored(c.do(ctx, ...range_args('ZRANGEBYSCORE', key, by.min, by.max, by, true))!.strings()!)
}

// zrev_range_by_score returns the members whose scores are in the range,
// from the highest score.
pub fn (mut c Client) zrev_range_by_score(ctx context.Context, key string, by ZRangeBy) ![]string {
	return c.do(ctx, ...range_args('ZREVRANGEBYSCORE', key, by.max, by.min, by, false))!.strings()
}

// zrem_range_by_score removes the members whose scores are in the range,
// and returns how many it removed.
pub fn (mut c Client) zrem_range_by_score(ctx context.Context, key string, min string, max string) !i64 {
	return c.do(ctx, 'ZREMRANGEBYSCORE', key, min, max)!.int()
}

// range_args is a range command, as go-redis writes it: LIMIT only when
// the range has an offset or a count.
fn range_args(command string, key string, from string, to string, by ZRangeBy, scores bool) []string {
	mut args := [command, key, from, to]
	if scores {
		args << 'WITHSCORES'
	}
	if by.offset != 0 || by.count != 0 {
		args << ['LIMIT', by.offset.str(), by.count.str()]
	}
	return args
}

fn scored(parts []string) ![]Z {
	mut out := []Z{cap: parts.len / 2}
	for i := 0; i + 1 < parts.len; i += 2 {
		out << Z{
			member: parts[i]
			score:  parse_score(parts[i + 1])!
		}
	}
	return out
}

// score_text writes a score as go-redis does, in the fewest digits that
// read back as the same number, without an exponent.
fn score_text(score f64) string {
	return numeric.format_float(score, `f`, 64)
}

fn parse_score(text string) !f64 {
	return match text {
		'inf', '+inf' { math.inf(1) }
		'-inf' { math.inf(-1) }
		else { strconv.atof64(text) or { error('redis: the score ${go_quote(text)} is not a number') } }
	}
}
