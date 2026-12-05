module log

import context
import math
import time

@[heap]
struct Lines {
mut:
	items []string
}

fn collect(mut lines Lines) &LineWriter {
	return line_writer(fn [mut lines] (line string) {
		lines.items << line
	})
}

fn test_a_text_handler_writes_slogs_format() {
	mut lines := &Lines{}
	logger := new(new_text_handler(collect(mut lines), level: level_debug))
	ctx := context.background()
	logger.debug(ctx, 'query', attr('sql', 'select * from users where id = ?'), attr('duration_ms',
		0.25), attr('dialect', 'sqlite'), attr('empty', ''))
	assert lines.items.len == 1
	line := lines.items[0]
	assert line.starts_with('time=')
	assert line.contains(' level=DEBUG msg=query sql="select * from users where id = ?" duration_ms=0.25 dialect=sqlite empty=""\n'), line
}

fn test_a_handler_leaves_out_levels_below_its_minimum() {
	mut lines := &Lines{}
	logger := new(new_json_handler(collect(mut lines)))
	logger.debug(context.background(), 'hidden')
	logger.info(context.background(), 'shown', attr('n', 3), attr('ok', true), attr('at',
		time.unix(0)))
	assert lines.items.len == 1
	assert lines.items[0].contains('"level":"INFO","msg":"shown","n":3,"ok":true,"at":"1970-01-01T00:00:00Z"}'), lines.items[0]
}

fn test_context_values_replace_in_place_and_can_be_removed() {
	ctx := with(with(context.background(), attr('a', '1'), attr('b', '2')), attr('a', '3'))
	assert attrs_of(ctx).map(it.key) == ['a', 'b']
	assert (value_of(ctx, 'a') or { Value(Null{}) }).text() == '3'
	assert attrs_of(without(ctx, 'a')).map(it.key) == ['b']
	assert parse_level('WARNING')! == level_warn
}

fn test_levels_name_their_distance() {
	assert Level(-4).str() == 'DEBUG'
	assert Level(-2).str() == 'DEBUG+2'
	assert Level(1).str() == 'INFO+1'
	assert Level(3).str() == 'INFO+3'
	assert Level(12).str() == 'ERROR+4'
	assert Level(-5).str() == 'DEBUG-1'
}

fn test_durations_read_as_gos() {
	assert duration_text(0) == '0s'
	assert duration_text(1) == '1ns'
	assert duration_text(1500 * time.microsecond) == '1.5ms'
	assert duration_text(1100) == '1.1µs'
	assert duration_text(90 * time.second) == '1m30s'
	assert duration_text(time.hour) == '1h0m0s'
	assert duration_text(-2500 * time.millisecond) == '-2.5s'
}

// The Go port's log/log_test.go TestValuesReachEveryLineLoggedWithTheContext
// and TestValuesReadBack, and loghandler's top-level context attributes.
fn test_values_reach_every_line_logged_with_the_context() {
	mut lines := &Lines{}
	logger := new(new_context_handler(new_text_handler(collect(mut lines))))
	mut ctx := with(context.background(), attr('tenant', 'acme'), attr('plan', 'pro'))
	ctx = with(ctx, attr('plan', 'enterprise'))
	logger.info(ctx, 'checkout')
	logger.with_group('order').info(ctx, 'paid', attr('total', 42))
	logger.info(without(ctx, 'plan'), 'refund')
	assert lines.items[0].contains('msg=checkout tenant=acme plan=enterprise\n'), lines.items[0]
	assert lines.items[1].contains('msg=paid tenant=acme plan=enterprise order.total=42\n'), lines.items[1]
	assert lines.items[2].contains('msg=refund tenant=acme\n'), lines.items[2]
}

fn test_json_lines_group_the_context_and_lead_with_request_ids() {
	mut lines := &Lines{}
	logger := new(new_context_handler(new_json_handler(collect(mut lines)),
		group_context: true))
	mut ctx := with_request_id(context.background(), 'req-1')
	ctx = with_entry(ctx, attr('command', 'posts:prune'))
	ctx = with(ctx, attr('tenant', 'acme'))
	logger.with(attr('a', 1)).with_group('g').info(ctx, 'hi', attr('b', 2))
	assert lines.items[0].contains('"msg":"hi","a":1,"request_id":"req-1","command":"posts:prune","context":{"tenant":"acme"},"g":{"b":2}}'), lines.items[0]
}

fn test_hidden_values_read_back_and_stay_out_of_logs() {
	mut lines := &Lines{}
	logger := new(new_context_handler(new_text_handler(collect(mut lines))))
	mut ctx := with(context.background(), attr('tenant', 'acme'))
	ctx = with_hidden(ctx, 'impersonator', i64(7))
	ctx = with_hidden(ctx, 'token', 'secret')
	logger.info(ctx, 'Order placed.')
	assert lines.items[0].ends_with('msg="Order placed." tenant=acme\n'), lines.items[0]

	assert value_of(ctx, 'impersonator') == none
	assert hidden[i64](ctx, 'impersonator')? == 7
	assert hidden[string](ctx, 'impersonator') == none
	assert hidden[i64](without_hidden(ctx, 'impersonator'), 'impersonator') == none
	assert hidden[string](ctx, 'token')? == 'secret'
}

fn test_a_hidden_value_reads_as_a_type_it_converts_to() {
	ctx := with_hidden(context.background(), 'impersonator', 7)
	assert hidden[i64](ctx, 'impersonator')? == 7
	assert hidden[string](ctx, 'impersonator') == none
	assert hidden[u8](with_hidden(ctx, 'n', -1), 'n') == none
}

struct HiddenPlan {
	name  string
	seats int
}

fn test_values_survive_their_json() {
	mut ctx := with(context.background(), attr('tenant', 'acme'), attr('user',
		7), attr('ratio', 0.5), group('team', attr('slug', 'core')))
	ctx = with_hidden(ctx, 'plan', HiddenPlan{'pro', 5})
	ctx = with_hidden(ctx, 'region', 'eu')
	ctx = with_entry(ctx, attr('command', 'posts:prune'))

	logged, carried := carry(ctx)!
	assert logged == '{"tenant":"acme","user":7,"ratio":0.5,"team":{"slug":"core"}}'
	assert carried == '{"plan":{"name":"pro","seats":5},"region":"eu"}'

	restored := restore(with(context.background(), attr('stale', 'x')), logged,
		carried)!
	attrs := attrs_of(restored)
	assert attrs.map(it.key) == ['tenant', 'user', 'ratio', 'team']
	assert attrs[1].value is i64
	assert attrs[2].value is f64
	assert attrs[3].value is Group
	assert hidden[HiddenPlan](restored, 'plan')? == HiddenPlan{'pro', 5}
	assert hidden[string](restored, 'region')? == 'eu'
	assert entry_of(restored).len == 0

	again, hidden_again := carry(restored)!
	assert again == logged
	assert hidden_again == carried
}

fn test_logged_values_that_arent_json_travel_as_their_text() {
	ctx := with(context.background(), duration('elapsed', 1500 * time.millisecond),
		attr('cause', error('connection reset')), attr('big', u64(1) << 63))
	logged, _ := carry(ctx)!
	assert logged == '{"elapsed":"1.5s","cause":"connection reset","big":9223372036854775808}'
	restored := restore(context.background(), logged, '')!
	big := attrs_of(restored)[2].value
	assert big is u64
	assert big as u64 == u64(1) << 63
}

fn test_a_hidden_value_that_isnt_json_names_its_key() {
	ctx := with_hidden(context.background(), 'ratio', math.nan())
	carry(ctx) or {
		assert err.msg().starts_with("the hidden context value `ratio` can't")
		return
	}
	assert false
}
