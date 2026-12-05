module main

import context
import os
import sync
import time
import laravel.db
import laravel.log
import laravel.tracing
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite

// The Go port's tests of prepared statements, streams and result sets
// that need a connection of their own: one with a listener, or a server
// of one kind.

fn open_conn(conn db.Connection) !context.Context {
	database := db.open(
		drivers:     [mysql.driver, postgres.driver, sqlite.driver]
		connections: {
			'default': conn
		}
	)!
	mut bg := context.background()
	return db.with_database(bg, database)
}

@[heap]
struct Executed {
mut:
	mu         &sync.Mutex = sync.new_mutex()
	statements []string
	durations  []i64
	logs       []string
}

fn listening(url string, mut executed Executed) !context.Context {
	return open_conn(db.Connection{
		url:      url
		listener: fn [mut executed] (_ context.Context, q db.ExecutedQuery) {
			executed.mu.lock()
			executed.statements << q.statement
			executed.durations << i64(q.duration)
			executed.mu.unlock()
		}
		logger:   log.new(log.new_text_handler(log.line_writer(fn [mut executed] (line string) {
			executed.mu.lock()
			executed.logs << line
			executed.mu.unlock()
		}), level: log.level_debug))
	})
}

fn test_prepared_statements_in_a_transaction_reach_the_listener() {
	mut executed := &Executed{}
	ctx := listening('sqlite::memory:', mut executed)!
	db.transaction(ctx, fn (tx context.Context) ! {
		db.exec(tx, 'create table notes (body text)')!
		mut insert := db.statement(tx, 'insert into notes (body) values (?)')!
		defer {
			insert.close()
		}
		insert.exec(tx, 'first')!
		mut count := db.statement(tx, 'select count(*) from notes')!
		defer {
			count.close()
		}
		notes := count.select_one[int](tx)!
		assert notes == 1
	})!
	assert executed.statements == ['begin', 'create table notes (body text)',
		'insert into notes (body) values (?)', 'select count(*) from notes', 'commit']
	for d in executed.durations {
		assert d >= 0 && d < i64(60_000_000_000)
	}
	assert executed.logs.any(it.contains('sql="insert into notes (body) values (?)"')), 'the logger logged ${executed.logs}'
}

fn test_a_canceled_stream_reports_the_cancellation() {
	mut executed := &Executed{}
	conn := listening('sqlite::memory:', mut executed)!
	mut parent := conn
	ctx, cancel := context.with_cancel(mut parent)
	query := 'with recursive n(i) as (select 1 union all select i + 1 from n where i < 100000) select i from n'
	mut rows := db.stream(ctx, query)!
	assert rows.next()!, 'the query returned no rows'
	cancel()
	mut read := 1
	mut failure := ''
	for {
		more := rows.next() or {
			failure = err.msg()
			break
		}
		if !more {
			break
		}
		read++
	}
	rows.close()
	assert db.is_canceled(IError(error(failure))), 'reading ${read} rows ended with `${failure}`, want the cancellation'
	assert query !in executed.statements, 'the listener saw the canceled query as a success'
}

fn test_a_failed_result_set_is_reported() {
	url := os.getenv('LARAVEL_TEST_MYSQL_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_MYSQL_URL isn\'t set')
		return
	}
	ctx := open_conn(db.Connection{
		url: url
	})!
	if _ := db.select_sets(ctx, 'select 1; select * from dbtest_missing') {
		assert false, 'select_sets succeeded, want the second statement\'s error'
	} else {
		assert err.msg().contains('dbtest_missing'), err.msg()
	}
}

fn prepared_reach_the_listener(name string, url string) ! {
	mut executed := &Executed{}
	ctx := listening(url, mut executed)!
	for statement in ['drop table if exists dbtest_prepared',
		'create table dbtest_prepared (id integer primary key, body varchar(255))',
		"insert into dbtest_prepared (id, body) values (1, 'first'), (2, null)"] {
		db.exec(ctx, statement)!
	}
	defer {
		db.exec(context.background(), 'drop table dbtest_prepared') or {}
		db.exec(ctx, 'drop table dbtest_prepared') or {}
	}
	executed.mu.lock()
	executed.statements = []string{}
	executed.durations = []i64{}
	executed.mu.unlock()
	dialect := db.dialect_of(ctx)!
	placeholder := if dialect == .postgres { '$1' } else { '?' }

	mut query := db.statement(ctx, 'select body from dbtest_prepared where id >= ? order by id')!
	defer {
		query.close()
	}
	mut rows := query.stream(ctx, 1)!
	mut got := []db.Value{}
	for rows.next()! {
		got << rows.row().values[0]
	}
	rows.close()
	assert got.len == 2 && got[0].string_or('') == 'first' && got[1] is db.Null, '${name}: the stream read ${got}, want first and NULL'
	body := query.select_one[db.Value](ctx, 2)!
	assert body is db.Null, '${name}: select_one read ${body}, want NULL'

	mut update := db.statement(ctx, "update dbtest_prepared set body = 'second' where id = ?")!
	defer {
		update.close()
	}
	result := update.exec(ctx, 2)!
	assert result.rows_affected == 1, '${name}: exec updated ${result.rows_affected} rows, want 1'

	duplicate := "insert into dbtest_prepared (id, body) values (?, 'again')"
	mut failing := db.statement(ctx, duplicate)!
	defer {
		failing.close()
	}
	if _ := failing.exec(ctx, 1) {
		assert false, '${name}: the duplicate insert succeeded'
	} else {
		assert err is db.QueryError, '${name}: the duplicate insert failed with ${err}, want a db.QueryError'
		if err is db.QueryError {
			assert err.stmt == duplicate.replace('?', placeholder)
		}
	}

	numbers := 'with recursive n(i) as (select 1 union all select i + 1 from n where i < 1000) select i from n'
	mut long := db.statement(ctx, numbers)!
	defer {
		long.close()
	}
	mut parent := ctx
	canceled, cancel := context.with_cancel(mut parent)
	mut many := long.stream(canceled)!
	assert many.next()!, '${name}: the long query returned no rows'
	cancel()
	mut failure := ''
	for {
		more := many.next() or {
			failure = err.msg()
			break
		}
		if !more {
			break
		}
	}
	many.close()
	assert db.is_canceled(IError(error(failure))), '${name}: the canceled rows ended with `${failure}`, want the cancellation'

	bodies := 'select body from dbtest_prepared where id >= ${placeholder} order by id'
	update_sql := "update dbtest_prepared set body = 'second' where id = ${placeholder}"
	executed.mu.lock()
	seen := executed.statements.clone()
	durations := executed.durations.clone()
	executed.mu.unlock()
	assert seen == [bodies, bodies, update_sql], '${name}: the listener saw ${seen}'
	for d in durations {
		assert d > 0 && d < i64(60_000_000_000)
	}
	executed.mu.lock()
	logs := executed.logs.join('')
	executed.mu.unlock()
	for sql in [bodies, update_sql, duplicate.replace('?', placeholder)] {
		quoted := '"' + sql.replace('"', '\\"') + '"'
		assert logs.contains('sql=${quoted}'), '${name}: the logger didn\'t log ${sql}:\n${logs}'
	}
}

fn test_prepared_statements_reach_the_listener() {
	dir := os.join_path(os.temp_dir(), 'laravel_prepared_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	for name, url in {
		'sqlite':   'sqlite:${dir}/database.sqlite'
		'postgres': os.getenv('LARAVEL_TEST_POSTGRES_URL')
		'mysql':    os.getenv('LARAVEL_TEST_MYSQL_URL')
		'mariadb':  os.getenv('LARAVEL_TEST_MARIADB_URL')
	} {
		if url == '' {
			eprintln('skipped ${name}: no database URL is set')
			continue
		}
		prepared_reach_the_listener(name, url)!
	}
}

// A context with a tracer traces each statement as a client span named
// for its operation and table, with its SQL's literals replaced, as the
// Go port's db tracing does.

struct SpanRecord {
mut:
	name   string
	kind   tracing.Kind
	attrs  map[string]string
	failed string
}

@[heap]
struct RecordingTracer {
mut:
	spans []&SpanRecord
}

@[heap]
struct RecordingSpan {
mut:
	record &SpanRecord
}

fn (mut s RecordingSpan) set(attr tracing.Attr) {
	s.record.attrs[attr.key] = attr.value
}

fn (mut s RecordingSpan) end(failed ?IError) {
	if problem := failed {
		s.record.failed = problem.msg()
	}
}

fn (mut t RecordingTracer) start(ctx context.Context, name string, kind tracing.Kind, _ time.Time, attrs []tracing.Attr) (context.Context, tracing.Span) {
	mut record := &SpanRecord{
		name: name
		kind: kind
	}
	for a in attrs {
		record.attrs[a.key] = a.value
	}
	t.spans << record
	return ctx, tracing.Span(&RecordingSpan{
		record: record
	})
}

fn test_statements_are_traced_as_client_spans() {
	mut tracer := &RecordingTracer{}
	conn := open_conn(db.Connection{
		url: 'sqlite::memory:'
	})!
	ctx := tracing.with_tracer(conn, tracer)
	db.exec(ctx, 'create table orders (id integer, note text)')!
	db.exec(ctx, "insert into orders (id, note) values (1, 'secret')")!
	db.table('orders').where_eq('id', 1).count(ctx)!
	if _ := db.exec(ctx, 'insert into missing values (1)') {
		assert false
	}
	names := tracer.spans.map(it.name)
	assert names == ['CREATE orders', 'INSERT orders', 'SELECT orders', 'INSERT missing'], '${names}'
	insert := tracer.spans[1]
	assert insert.kind == .client
	assert insert.attrs['db.system.name'] == 'sqlite'
	assert insert.attrs['db.operation.name'] == 'INSERT'
	assert insert.attrs['db.collection.name'] == 'orders'
	assert insert.attrs['db.query.text'] == 'insert into orders (id, note) values (?, ?)'
	assert tracer.spans[3].failed.contains('missing')
	assert tracer.spans[3].attrs['db.response.status_code'] == '1'
}
