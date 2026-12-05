// Module gosuite holds the Go port's own database tests, written again
// in V. They are the proof that a query means the same in both: each
// test builds what the Go test builds and expects what it expects.
// Each driver's test file opens a database and calls run.
module gosuite

import context
import time
import laravel.db

pub struct Post {
pub:
	id           i64
	user_id      i64
	title        string
	body         ?string
	votes        i64
	published_at ?time.Time
}

const published = time.new(year: 2026, month: 11, day: 10, hour: 12)

// tables returns the statements that build the tables the tests read.
fn tables(dialect db.Dialect) []string {
	mut id := 'integer primary key autoincrement'
	mut reference := 'integer'
	mut timestamp := 'datetime'
	if dialect == .postgres {
		id = 'bigserial primary key'
		reference = 'bigint'
		timestamp = 'timestamp(0)'
	} else if dialect in [.mysql, .mariadb] {
		id = 'bigint unsigned auto_increment primary key'
		reference = 'bigint unsigned'
	}
	return [
		'drop table if exists dbtest_posts',
		'drop table if exists dbtest_users',
		'create table dbtest_users (id ${id}, name varchar(255) not null, email varchar(255) not null unique)',
		'create table dbtest_posts (id ${id}, user_id ${reference} not null references dbtest_users (id), title varchar(255) not null, body text, votes integer not null default 0, published_at ${timestamp} null)',
	]
}

fn insert(ctx context.Context, table string, values db.Values) !i64 {
	return db.table(table).insert_get_id(ctx, values)
}

// reset builds the tables again with the rows every test starts from.
fn reset(ctx context.Context) ! {
	for statement in tables(db.dialect_of(ctx)!) {
		db.exec(ctx, statement)!
	}
	id := insert(ctx, 'dbtest_users', {
		'name':  'Taylor'
		'email': 'taylor@laravel.com'
	})!
	insert(ctx, 'dbtest_posts', {
		'user_id':      id
		'title':        'Hello'
		'votes':        12
		'published_at': published
	})!
	insert(ctx, 'dbtest_posts', {
		'user_id':      id
		'title':        'Popular'
		'votes':        99
		'published_at': published
	})!
	insert(ctx, 'dbtest_posts', {
		'user_id': id
		'title':   'Draft'
		'votes':   500
	})!
}

fn titles(ctx context.Context, q db.Query) ![]string {
	return q.pluck[string](ctx, 'title')
}

fn check(condition bool, what string) ! {
	if !condition {
		return error(what)
	}
}

// same checks that a query keeps the posts with these titles, in order.
fn same(ctx context.Context, q db.Query, want []string, what string) ! {
	got := titles(ctx, q) or { return error('${what}: ${err.msg()}') }
	if got != want {
		return error('${what}: kept ${got}, want ${want}')
	}
}

// failure returns the message of the error a function returns, or ''.
fn failure(work fn () !) string {
	work() or { return err.msg() }
	return ''
}

struct Case {
	name string
	run  fn (ctx context.Context) ! = unsafe { nil }
}

// run runs every test on the context's database. It drops and builds the
// dbtest_ tables before each one.
pub fn run(ctx context.Context) ! {
	mut cases := []Case{}
	cases << query_cases()
	cases << json_cases()
	cases << join_cases()
	cases << write_cases()
	cases << aggregate_cases()
	cases << paginate_cases()
	cases << builder_cases()
	cases << schema_cases()
	cases << query_schema_cases()
	cases << json_column_cases()
	cases << transaction_cases()
	cases << type_cases()
	cases << concurrency_cases()
	cases << vector_cases()
	for c in cases {
		reset(ctx)!
		c.run(ctx) or { return error('${c.name} (${db.dialect_of(ctx)!}): ${err.msg()}') }
	}
	for statement in tables(db.dialect_of(ctx)!)[..2] {
		db.exec(ctx, statement)!
	}
}
