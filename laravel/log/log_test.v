module log

import context
import time

@[heap]
struct Lines {
mut:
	items []string
}

fn test_a_text_handler_writes_slogs_format() {
	mut lines := &Lines{}
	mut logger := new(text_handler(fn [mut lines] (line string) {
		lines.items << line
	}, .debug))
	ctx := with(context.background(), attr('request_id', 'abc'))
	logger.debug(ctx, 'query', attr('sql', 'select * from users where id = ?'), attr('duration_ms',
		0.25), attr('dialect', 'sqlite'), attr('empty', ''))
	assert lines.items.len == 1
	line := lines.items[0]
	assert line.starts_with('time=')
	assert line.contains(' level=DEBUG msg=query sql="select * from users where id = ?" duration_ms=0.25 dialect=sqlite empty="" request_id=abc\n'), line
}

fn test_a_handler_leaves_out_levels_below_its_minimum() {
	mut lines := &Lines{}
	mut logger := new(json_handler(fn [mut lines] (line string) {
		lines.items << line
	}, .info))
	logger.debug(context.background(), 'hidden')
	logger.info(context.background(), 'shown', attr('n', i64(3)), attr('ok', true), attr('at',
		time.unix(0)))
	assert lines.items.len == 1
	assert lines.items[0].contains('"level":"INFO","msg":"shown","n":3,"ok":true,"at":"1970-01-01T00:00:00'), lines.items[0]
}

fn test_context_values_can_be_replaced_and_removed() {
	ctx := with(with(context.background(), attr('a', '1'), attr('b', '2')), attr('a', '3'))
	assert attrs_of(ctx).map(it.key) == ['b', 'a']
	assert value_of(ctx, 'a')? == Value('3')
	assert attrs_of(without(ctx, 'a')).map(it.key) == ['b']
	assert parse_level('WARNING')! == .warn
}
