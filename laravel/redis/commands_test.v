// Hashes, lists, sets, sorted sets and pub/sub on a live server, when
// LARAVEL_TEST_REDIS_URL names one.
module redis

import context
import math
import os
import time

fn live_client(name string) ?&Client {
	url := os.getenv('LARAVEL_TEST_REDIS_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_REDIS_URL is not set')
		return none
	}
	opts := parse_url(url) or { panic(err) }
	mut c := new_client(Options{
		...opts
		db: 10
	})
	ctx := context.background()
	keys := c.keys(ctx, 'commandstest_${name}*') or { panic(err) }
	if keys.len > 0 {
		c.del(ctx, ...keys) or { panic(err) }
	}
	return c
}

fn test_hashes_lists_and_sets() {
	mut c := live_client('collections') or { return }
	ctx := context.background()
	assert c.hset(ctx, 'commandstest_collections:h', {
		'status': 'done'
		'pages':  '3'
	})! == 2
	assert c.hget(ctx, 'commandstest_collections:h', 'status')! == 'done'
	assert c.hincr_by(ctx, 'commandstest_collections:h', 'pages', 2)! == 5
	assert c.hget_all(ctx, 'commandstest_collections:h')! == {
		'status': 'done'
		'pages':  '5'
	}
	assert c.hdel(ctx, 'commandstest_collections:h', 'pages', 'missing')! == 1
	c.hget(ctx, 'commandstest_collections:h', 'pages') or { assert err is NilReply }
	assert c.hget_all(ctx, 'commandstest_collections:none')!.len == 0

	assert c.rpush(ctx, 'commandstest_collections:l', 'b', 'c')! == 2
	assert c.lpush(ctx, 'commandstest_collections:l', 'a')! == 3
	assert c.lrange(ctx, 'commandstest_collections:l', 0, -1)! == ['a', 'b', 'c']
	assert c.llen(ctx, 'commandstest_collections:l')! == 3
	assert c.lrange(ctx, 'commandstest_collections:none', 0, -1)! == []string{}

	assert c.sadd(ctx, 'commandstest_collections:s', 'x', 'y', 'x')! == 2
	assert c.sis_member(ctx, 'commandstest_collections:s', 'y')!
	assert c.srem(ctx, 'commandstest_collections:s', 'y')! == 1
	assert c.smembers(ctx, 'commandstest_collections:s')! == ['x']
}

fn test_sorted_sets_read_ranges_of_scores() {
	mut c := live_client('zset') or { return }
	ctx := context.background()
	key := 'commandstest_zset'
	members := [Z{
		score:  1.5
		member: 'a'
	}, Z{
		score:  2
		member: 'b'
	}, Z{
		score:  3
		member: 'c'
	}, Z{
		score:  10
		member: 'd'
	}]
	assert c.zadd(ctx, key, members)! == 4
	moved := Z{
		score:  4
		member: 'c'
	}
	assert c.zadd(ctx, key, [moved])! == 0
	assert c.zcard(ctx, key)! == 4
	assert c.zscore(ctx, key, 'a')! == 1.5
	assert c.zincr_by(ctx, key, 0.25, 'a')! == 1.75
	c.zscore(ctx, key, 'missing') or { assert err is NilReply }
	assert c.zrange(ctx, key, 0, -1)! == ['a', 'b', 'c', 'd']
	assert c.zrange_by_score(ctx, key, max: '4')! == ['a', 'b', 'c']
	assert c.zrange_by_score(ctx, key, min: '(2', max: '+inf')! == ['c', 'd']
	assert c.zrange_by_score(ctx, key, offset: 1, count: 2)! == ['b', 'c']
	assert c.zrev_range_by_score(ctx, key, min: '2')! == ['d', 'c', 'b']
	high := c.zrange_by_score_with_scores(ctx, key, min: '4')!
	assert high.len == 2 && high[0].member == 'c' && high[0].score == 4 && high[1].member == 'd'
		&& high[1].score == 10
	top := Z{
		score:  math.inf(1)
		member: 'top'
	}
	assert c.zadd(ctx, key, [top])! == 1
	assert c.zrev_range_by_score_top(ctx, key) == 'top'
	assert c.zrem(ctx, key, 'top', 'missing')! == 1
	assert c.zrem_range_by_score(ctx, key, '-inf', '2')! == 2
	assert c.zrange(ctx, key, 0, -1)! == ['c', 'd']
	assert score_text(0.1) == '0.1' && score_text(1e21) == '1000000000000000000000'
}

fn (mut c Client) zrev_range_by_score_top(ctx context.Context, key string) string {
	found := c.zrange_by_score_with_scores(ctx, key, min: '(10') or { panic(err) }
	assert found.len == 1 && math.is_inf(found[0].score, 1)
	return found[0].member
}

// receive waits up to two seconds for a message.
fn receive(messages chan Message) ?Message {
	select {
		message := <-messages {
			return message
		}
		2 * time.second {
			return none
		}
	}
	return none
}

fn test_a_subscription_receives_what_is_published() {
	mut c := live_client('pubsub') or { return }
	ctx := context.background()
	mut subscription := c.subscribe(ctx, 'commandstest_orders')
	messages := subscription.channel()
	// The subscription is in place once a publish reaches it.
	mut got := Message{}
	for _ in 0 .. 50 {
		if c.publish(ctx, 'commandstest_orders', '{"id":42}')! == 1 {
			got = receive(messages) or { panic('no message came') }
			break
		}
		time.sleep(20 * time.millisecond)
	}
	assert got == Message{
		channel: 'commandstest_orders'
		payload: '{"id":42}'
	}

	subscription.psubscribe(ctx, 'commandstest_users.*')!
	for _ in 0 .. 50 {
		if c.publish(ctx, 'commandstest_users.created', 'Taylor')! == 1 {
			break
		}
		time.sleep(20 * time.millisecond)
	}
	assert receive(messages) or { panic('no pattern message came') } == Message{
		channel: 'commandstest_users.created'
		pattern: 'commandstest_users.*'
		payload: 'Taylor'
	}

	// A lost connection is replaced, and subscribes again.
	c.do(ctx, 'CLIENT', 'KILL', 'TYPE', 'pubsub')!
	mut reached := false
	for _ in 0 .. 100 {
		if c.publish(ctx, 'commandstest_orders', 'again')! == 1 {
			reached = true
			break
		}
		time.sleep(20 * time.millisecond)
	}
	assert reached
	assert receive(messages) or { panic('no message after the reconnect') }.payload == 'again'

	subscription.unsubscribe(ctx, 'commandstest_orders')!
	for _ in 0 .. 50 {
		if c.publish(ctx, 'commandstest_orders', 'gone')! == 0 {
			break
		}
		time.sleep(20 * time.millisecond)
	}
	assert c.publish(ctx, 'commandstest_orders', 'gone')! == 0

	subscription.close()
	subscription.close()
	_ := <-messages or {
		assert c.publish(ctx, 'commandstest_users.x', 'after')! == 0
		return
	}
	assert false, 'the channel stayed open'
}
