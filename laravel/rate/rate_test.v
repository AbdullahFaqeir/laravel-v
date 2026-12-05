module rate

import context
import sync
import time
import laravel.cache
import laravel.date
import laravel.validation

// bubble returns a context whose application has a memory cache, on a
// stopped clock, which sleep moves forward.
fn bubble() (context.Context, &date.Clock) {
	mut clock := date.new_clock()
	clock.stop_at(time.now())
	ctx := cache.with_caches(date.with_clock(context.background(), clock), &cache.Caches{
		default_cache: cache.new(cache.new_memory_store(), '')
	})
	return ctx, clock
}

fn sleep(mut clock date.Clock, d time.Duration) {
	clock.stop_at(clock.now().add(d))
}

// burst attempts until the limit refuses, and returns how many attempts it
// allowed and how long the refused one waits.
fn burst(ctx context.Context, key string, limit Limit) (int, time.Duration) {
	mut allowed := 0
	for {
		attempt(ctx, key, limit) or {
			if err is TooManyAttempts {
				return allowed, err.retry_after
			}
			panic(err)
		}
		allowed++
	}
	return allowed, 0
}

fn test_a_limit_allows_a_burst_then_one_attempt_each_interval() {
	ctx, mut clock := bubble()
	limit := per_minute(60)
	quota := attempt(ctx, 'api', limit)!
	assert quota == Quota{60, 59}
	allowed, wait := burst(ctx, 'api', limit)
	assert allowed == 59 && wait == time.second, 'the burst allowed ${allowed} more and waits ${wait}'
	sleep(mut clock, time.second)
	allowed2, wait2 := burst(ctx, 'api', limit)
	assert allowed2 == 1 && wait2 == time.second
	// A quiet minute fills the bucket again.
	sleep(mut clock, 62 * time.second)
	assert check(ctx, 'api', limit)!.remaining == 60
}

fn test_a_limit_of_one_waits_exactly_its_span() {
	ctx, mut clock := bubble()
	limit := per_hour(1)
	allowed, wait := burst(ctx, 'report', limit)
	assert allowed == 1 && wait == time.hour
	// The refused attempts didn't count, so the wait didn't grow.
	sleep(mut clock, time.hour - time.nanosecond)
	if _ := attempt(ctx, 'report', limit) {
		assert false, 'an attempt a nanosecond early was allowed'
	}
	sleep(mut clock, time.nanosecond)
	attempt(ctx, 'report', limit)!
}

fn test_limits_that_dont_divide_their_span_allow_exactly_their_max() {
	ctx, _ := bubble()
	for max in [3, 7, 1000] {
		allowed, _ := burst(ctx, max.str(), per_second(max))
		assert allowed == max, 'per_second(${max}) allowed ${allowed}'
	}
}

fn test_keys_count_separately() {
	ctx, _ := bubble()
	burst(ctx, 'taylor', per_minute(2))
	attempt(ctx, 'abigail', per_minute(2))!
	attempt(ctx, 'taylor', per_second(2))!
}

fn test_a_key_keeps_the_share_of_its_limit_it_used_when_the_limit_changes() {
	ctx, _ := bubble()
	for _ in 0 .. 2 {
		attempt(ctx, 'team:42', per_minute(4))!
	}
	assert check(ctx, 'team:42', per_minute(2))!.remaining == 1
}

fn test_check_hit_and_clear_count_only_some_attempts() {
	ctx, _ := bubble()
	limit := per_minute(2)
	for _ in 0 .. 3 {
		assert check(ctx, 'login', limit)!.remaining == 2, "check mustn't count"
	}
	// hit counts even past the limit.
	for _ in 0 .. 3 {
		hit(ctx, 'login', limit)!
	}
	check(ctx, 'login', limit) or {
		assert err is TooManyAttempts
		if err is TooManyAttempts {
			assert err.retry_after == time.minute, 'the third hit is one interval past the two the limit allows'
		}
	}
	clear(ctx, 'login')!
	assert check(ctx, 'login', limit)!.remaining == 2
}

fn test_an_attempt_over_one_of_several_limits_counts_against_none() {
	ctx, _ := bubble()
	a_second, a_minute := per_second(5), per_minute(2)
	quota := attempt(ctx, 'export', a_second, a_minute)!
	assert quota == Quota{2, 1}, "the first attempt left ${quota}, want the minute's 1 of 2"
	attempt(ctx, 'export', a_second, a_minute)!
	if _ := attempt(ctx, 'export', a_second, a_minute) {
		assert false, 'the third attempt was allowed'
	} else {
		assert err is TooManyAttempts
		if err is TooManyAttempts {
			assert err.limit == 2
		}
	}
	assert check(ctx, 'export', a_second)!.remaining == 3
}

fn test_too_many_attempts_says_when_to_retry() {
	err := TooManyAttempts{
		limit:       60
		retry_after: 1500 * time.millisecond
	}
	headers := err.response_headers()
	assert headers['Retry-After'] == '2'
	assert headers['X-Ratelimit-Limit'] == '60'
	assert headers['X-Ratelimit-Remaining'] == '0'
	reset := headers['X-Ratelimit-Reset'].i64()
	now := time.now().unix()
	assert reset >= now + 1 && reset <= now + 2
	assert err.code() == 429
}

@[heap]
struct Allowed {
mut:
	mu    sync.Mutex
	count int
	errs  []string
}

fn test_attempts_that_race_allow_exactly_the_limit() {
	ctx, _ := bubble()
	mut allowed := &Allowed{}
	mut threads := []thread{}
	for _ in 0 .. 40 {
		threads << spawn fn [ctx, mut allowed] () {
			attempt(ctx, 'signups', per_minute(15)) or {
				if err !is TooManyAttempts {
					allowed.mu.lock()
					allowed.errs << err.msg()
					allowed.mu.unlock()
				}
				return
			}
			allowed.mu.lock()
			allowed.count++
			allowed.mu.unlock()
		}()
	}
	threads.wait()
	assert allowed.errs.len == 0, allowed.errs.str()
	assert allowed.count == 15, '${allowed.count} attempts were allowed, want 15'
}

fn test_on_reports_the_wait_as_a_field_error() {
	for wait, want in {
		9200 * time.millisecond: 'Try again in 10 seconds.'
		10 * time.second:        'Try again in 10 seconds.'
		300 * time.millisecond:  'Try again in 1 seconds.'
	} {
		got := TooManyAttempts{
			limit:       3
			retry_after: wait
		}.on('body', 'Try again in :seconds seconds.')
		assert got.fields == validation.Errors([
			validation.FieldError{
				field:    'body'
				messages: [want]
			},
		])
		assert got.bag == ''
	}
}

fn test_limits_write_as_go_writes_them() {
	assert per_minute(60).str() == '60/1m0s'
	assert per_hour(1).str() == '1/1h0m0s'
	assert per(3, 1500 * time.millisecond).str() == '3/1.5s'
	assert per_second(10).str() == '10/1s'
}
