// Module suite holds the database tests that every supported database must
// pass. Each driver's test file opens a database and calls run.
module suite

import context
import time
import laravel.db
import laravel.pagination
import laravel.schema

struct User {
	id         i64
	name       string
	email      string
	nickname   ?string
	created_at ?time.Time
}

struct Post {
	id           i64
	user_id      i64
	title        string
	body         ?string
	votes        int
	featured     bool
	price        ?f64
	kind         string
	meta         ?string
	cover        ?[]u8
	published_at ?time.Time
}

struct Line {
	id       i64
	name     string
	refunded ?i64
}

@[heap]
struct Log {
mut:
	lines []string
}

fn check(condition bool, what string) ! {
	if !condition {
		return error('FAILED: ${what}')
	}
}

fn create_users(ctx context.Context) ! {
	schema.create(ctx, 'users', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.string('email').unique()
		table.string('nickname').length(40).nullable()
		table.timestamps()
	})!
}

fn create_posts(ctx context.Context) ! {
	schema.create(ctx, 'posts', fn (mut table schema.Blueprint) {
		table.id()
		table.foreign_id('user_id').constrained().cascade_on_delete()
		table.string('title')
		table.text('body').nullable()
		table.integer('votes').default(0)
		table.boolean('featured').default(false)
		table.decimal('price', 10, 2).nullable()
		table.enumeration('kind', 'article', 'video').default('article')
		table.json('meta').nullable()
		table.binary('cover').nullable()
		table.timestamp('published_at').nullable()
		table.index('user_id', 'published_at')
	})!
	schema.create(ctx, 'refunds', fn (mut table schema.Blueprint) {
		table.id()
		table.big_integer('post_id')
		table.integer('amount')
	})!
}

fn titles(posts []Post) []string {
	return posts.map(it.title)
}

// failure_kind runs an action that must fail, and returns the kind of its
// failure, or none when it succeeded.
fn failure_kind(action fn () !) ?db.Failure {
	action() or { return db.failure_of(err) }
	return none
}

fn kind_name(kind ?db.Failure) string {
	return if k := kind { k.str() } else { 'no failure' }
}

// run executes every check against the database ctx carries, and returns
// the first one that fails. The database must be empty.
pub fn run(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	migrations := [
		db.Migration{
			name: '2026_01_02_000000_create_posts'
			run:  create_posts
		},
		db.Migration{
			name: '2026_01_01_000000_create_users'
			run:  create_users
		},
	]
	migrator := db.Migrator{
		migrations: migrations
	}
	check(migrator.status(ctx)!.map(it.batch) == [0, 0], 'both migrations are pending')!
	check(!db.has_table(ctx, 'migrations')!, 'reading the status creates nothing')!
	check(migrator.migrate(ctx)! == 2, 'two migrations run')!
	check(migrator.migrate(ctx)! == 0, 'nothing runs twice')!
	statuses := migrator.status(ctx)!
	check(statuses.map(it.name) == ['2026_01_01_000000_create_users', '2026_01_02_000000_create_posts']
		&& statuses.map(it.batch) == [1, 1], 'both migrations are recorded, in name order')!
	mut found := schema.table_names(ctx)!
	found.sort()
	check(found == ['migrations', 'posts', 'refunds', 'users'], 'tables exist: ${found}')!
	check(schema.column_names(ctx, 'users')! == ['id', 'name', 'email', 'nickname', 'created_at', 'updated_at'],
		'users columns')!
	check(schema.has_column(ctx, 'posts', 'votes')! && !schema.has_column(ctx, 'posts', 'nope')!,
		'has_column')!

	// --- writes and typed reads
	joined := time.parse('2026-12-04 17:30:00')!
	taylor := db.table('users').insert_get_id(ctx, {
		'name':       'Taylor'
		'email':      'taylor@example.com'
		'created_at': joined
	})!
	abigail := db.table('users').insert_get_id(ctx, {
		'name':     "Abigail O'Neil; drop table users; --"
		'email':    'abigail@example.com'
		'nickname': 'abi'
	})!
	check(taylor == 1 && abigail == 2, 'insert_get_id returns 1 then 2, got ${taylor} and ${abigail}')!
	users := db.table('users').order_by('id').get[User](ctx)!
	check(users[0].nickname == none && users[1].nickname or { '' } == 'abi', 'NULL and text read back')!
	check(users[1].name.contains('drop table users'), 'a value with SQL in it is only a value')!
	check((users[0].created_at or { time.Time{} }).format_ss() == '2026-12-04 17:30:00', 'a time round-trips: ${users[0].created_at}')!
	check(users[1].created_at == none, 'a NULL time is none')!

	published := time.parse('2026-02-01 08:00:00')!
	db.table('posts').insert_many(ctx, [
		{
			'user_id':      db.Value(taylor)
			'title':        'Alpha'
			'votes':        10
			'featured':     true
			'price':        19.99
			'meta':         '{"tags":["a","b"]}'
			'cover':        [u8(0), 1, 254, 255]
			'published_at': published
			'body':         'First'
		},
	])!
	rest := [['Bravo', '150', '0'], ['Charlie', '300', '1'], ['delta', '75', '0']]
	for i, p in rest {
		db.table('posts').insert(ctx, {
			'user_id':  db.Value(if i % 2 == 0 { abigail } else { taylor })
			'title':    p[0]
			'votes':    p[1].int()
			'featured': p[2] == '1'
		})!
	}
	alpha := db.table('posts').find[Post](ctx, 1)!
	check(alpha.featured && alpha.votes == 10 && alpha.kind == 'article', 'booleans, integers and defaults')!
	check(alpha.price or { 0 } == 19.99, 'a decimal reads as a number: ${alpha.price}')!
	check((alpha.meta or { '' }).replace(' ', '') == '{"tags":["a","b"]}', 'json text: ${alpha.meta}')!
	check(alpha.cover or { []u8{} } == [u8(0), 1, 254, 255], 'binary data round-trips: ${alpha.cover}')!
	check((alpha.published_at or { time.Time{} }).format_ss() == '2026-02-01 08:00:00', 'a timestamp round-trips')!
	bravo := db.table('posts').where_eq('title', 'Bravo').first[Post](ctx)!
	check(!bravo.featured && bravo.body == none && bravo.price == none && bravo.cover == none, 'NULLs read as none')!

	// --- conditions
	q := db.table('posts').order_by('id')
	check(titles(q.where_gt('votes', 100).get[Post](ctx)!) == ['Bravo', 'Charlie'], 'where_gt')!
	check(titles(q.where_le('votes', 10).or_where_ge('votes', 300).get[Post](ctx)!) == ['Alpha', 'Charlie'],
		'or_where')!
	check(titles(q.where_in('id', [1, 4]).get[Post](ctx)!) == ['Alpha', 'delta'], 'where_in')!
	check(q.where_in('title', []string{}).count(ctx)! == 0 && q.where_not_in('title', []string{}).count(ctx)! == 4,
		'empty lists')!
	check(titles(q.where_between('votes', 50, 200).get[Post](ctx)!) == ['Bravo', 'delta'], 'where_between')!
	check(titles(q.where_null('published_at').get[Post](ctx)!) == ['Bravo', 'Charlie', 'delta'],
		'where_null')!
	check(q.where('published_at', '<>', db.null).count(ctx)! == 1, 'comparing with null')!
	check(titles(q.where_eq('featured', true).get[Post](ctx)!) == ['Alpha', 'Charlie'], 'a boolean condition')!
	check(titles(q.where_like('title', 'D%', false).get[Post](ctx)!) == ['delta'], 'like, ignoring case')!
	check(q.where_like('title', 'D%', true).count(ctx)! == 0, 'like, minding case')!
	check(titles(q.where_like('title', 'd_lt%', true).get[Post](ctx)!) == ['delta'], 'like with _')!
	grouped := q.where_not_null('user_id').where_group(fn (q db.Query) db.Query {
		return q.where_eq('featured', true).or_where_ge('votes', 150)
	})
	check(titles(grouped.get[Post](ctx)!) == ['Alpha', 'Bravo', 'Charlie'], 'grouped conditions')!
	check(titles(q.where_column('votes', '>', 'user_id').where_lt('votes', 100).get[Post](ctx)!) == [
		'Alpha',
		'delta',
	], 'where_column')!
	check(db.select[string](ctx, 'select title from posts where votes > ? and title in (?) order by id',
		5, db.in_list(['Alpha', 'delta', 'nope']))! == ['Alpha', 'delta'], 'raw select with a list')!

	// --- ordering, aggregates, joins, pages
	check(titles(db.table('posts').order_by_desc('votes').limit(2).offset(1).get[Post](ctx)!) == [
		'Bravo',
		'delta',
	], 'limit and offset')!
	check(titles(db.table('posts').order_by('id').offset(3).get[Post](ctx)!) == ['delta'], 'offset alone')!
	check(db.table('posts').sum[i64](ctx, 'votes')! == 535, 'sum')!
	check(db.table('posts').max[i64](ctx, 'votes')! == 300 && db.table('posts').min[i64](ctx, 'votes')! == 10,
		'max and min')!
	check(db.table('posts').where_eq('user_id', taylor).avg[f64](ctx, 'votes')! == 155.0, 'avg')!
	check(db.table('posts').where_gt('votes', 9999).max[db.Value](ctx, 'votes')!.is_null(), 'max of nothing is NULL')!
	check(db.table('posts').limit(3).count(ctx)! == 3 && db.table('posts').select('user_id').distinct().count(ctx)! == 2,
		'counting a limited and a distinct query')!
	check(db.table('posts').in_random_order().pluck[i64](ctx, 'id')!.len == 4, 'random order')!
	check(db.table('users').where_eq('name', 'Taylor').value[string](ctx, 'email')! == 'taylor@example.com',
		'value')!
	check(db.table('posts').where_gt('votes', 200).exists(ctx)! && !db.table('posts').where_gt('votes',
		1000).exists(ctx)!, 'exists')!
	db.table('refunds').insert(ctx, {
		'post_id': 2
		'amount':  40
	})!
	lines := db.table('posts as p').join('users as u', 'u.id', '=', 'p.user_id').left_join('refunds as r',
		'r.post_id', '=', 'p.id').select('p.id', 'u.name', 'r.amount as refunded').order_by('p.id').limit(2).get[Line](ctx)!
	check(lines[0].name == 'Taylor' && lines[0].refunded == none && lines[1].refunded or { 0 } == 40,
		'joins')!
	page := db.table('posts').order_by('id').paginate[Post](ctx, pagination.Page{
		number: 2
		size:   3
		url:    '/posts'
	})!
	check(page.total() == 4 && page.last_page() == 2 && titles(page.items()) == ['delta'],
		'paginate')!
	simple := db.table('posts').order_by('id').simple_paginate[Post](ctx, pagination.Page{
		size: 3
		url:  '/posts'
	})!
	check(simple.items().len == 3 && simple.has_more_pages(), 'simple_paginate')!

	// --- updates
	check(db.table('posts').where_eq('id', 4).update(ctx, {
		'title': 'Delta'
		'votes': db.raw('votes + ?', 5)
	})! == 1, 'update returns the rows it matched')!
	db.table('posts').where_eq('id', 4).increment(ctx, 'votes', 20)!
	db.table('posts').where_eq('id', 4).decrement(ctx, 'votes', 1)!
	delta := db.table('posts').find[Post](ctx, 4)!
	check(delta.title == 'Delta' && delta.votes == 99, 'update, increment and decrement: ${delta.votes}')!
	check(db.table('users').insert_or_ignore(ctx, [
		{
			'name':  'Dup'
			'email': 'taylor@example.com'
		},
		{
			'name':  'Jess'
			'email': 'jess@example.com'
		},
	])! == 1, 'insert_or_ignore skips the duplicate')!
	db.table('users').update_or_insert(ctx, {
		'email': 'jess@example.com'
	}, {
		'name': 'Jessica'
	})!
	check(db.table('users').where_eq('email', 'jess@example.com').value[string](ctx, 'name')! == 'Jessica',
		'update_or_insert')!

	// --- failures have the same kind everywhere
	unique := failure_kind(fn [ctx] () ! {
		db.table('users').insert(ctx, {
			'name':  'Again'
			'email': 'taylor@example.com'
		})!
	})
	check(unique or { db.Failure.other } == .unique_violation, 'a unique violation, got ${kind_name(unique)}')!
	orphan := failure_kind(fn [ctx] () ! {
		db.table('posts').insert(ctx, {
			'user_id': 9999
			'title':   'Orphan'
		})!
	})
	check(orphan or { db.Failure.other } == .foreign_key_violation, 'a foreign key violation, got ${kind_name(orphan)}')!
	// PostgreSQL and SQLite refuse the value with a check constraint; MySQL
	// and MariaDB have an enum type, whose error has no kind of its own.
	bad_kind := failure_kind(fn [ctx] () ! {
		db.table('posts').insert(ctx, {
			'user_id': 1
			'title':   'Bad kind'
			'kind':    'podcast'
		})!
	})
	expected_kind := if dialect in [.mysql, .mariadb] { db.Failure.other } else { db.Failure.check_violation }
	check(bad_kind != none && bad_kind or { db.Failure.unique_violation } == expected_kind,
		'an enum refuses other values, got ${kind_name(bad_kind)}')!
	missing_title := failure_kind(fn [ctx] () ! {
		db.table('posts').insert(ctx, {
			'user_id': 1
			'title':   db.null
		})!
	})
	check(missing_title or { db.Failure.other } == .not_null_violation, 'a not-null violation, got ${kind_name(missing_title)}')!
	misspelled := db.table('posts').where_eq('titel', 'x').count(ctx) or { -1 }
	check(misspelled == -1, 'a misspelled column is an error')!
	db.table('posts').find[Post](ctx, 12345) or { check(db.is_not_found(err) && err.code() == 404, 'find answers 404')! }

	// --- transactions
	before := db.table('posts').count(ctx)!
	db.transaction(ctx, fn (tx context.Context) ! {
		db.table('posts').insert(tx, {
			'user_id': 1
			'title':   'Rolled back'
		})!
		return error('stop')
	}) or { check(err.msg() == 'stop', 'the error comes back as it is')! }
	check(db.table('posts').count(ctx)! == before, 'a failed transaction leaves nothing')!
	mut log := &Log{}
	db.transaction(ctx, fn [mut log] (tx context.Context) ! {
		db.table('posts').insert(tx, {
			'user_id': 1
			'title':   'Kept'
		})!
		db.after_commit(tx, fn [mut log] (_ context.Context) ! {
			log.lines << 'after commit'
		})!
		db.transaction(tx, fn [mut log] (inner context.Context) ! {
			db.table('posts').insert(inner, {
				'user_id': 1
				'title':   'Inner, undone'
			})!
			db.after_commit(inner, fn [mut log] (_ context.Context) ! {
				log.lines << 'never: its savepoint rolled back'
			})!
			// this failure rolls back to the savepoint only
			db.table('users').insert(inner, {
				'name':  'Again'
				'email': 'taylor@example.com'
			})!
		}) or { log.lines << 'inner failed' }
		db.table('posts').insert(tx, {
			'user_id': 1
			'title':   'Also kept'
		})!
	})!
	check(log.lines == ['inner failed', 'after commit'], 'savepoints and after_commit: ${log.lines}')!
	check(db.table('posts').count(ctx)! == before + 2, 'the outer transaction kept its two rows')!
	check(db.table('posts').where_eq('title', 'Inner, undone').count(ctx)! == 0, 'the inner row is gone')!

	// --- deletes, cascades, truncate
	check(db.table('posts').where_in('title', ['Kept', 'Also kept']).delete(ctx)! == 2, 'delete returns its count')!
	db.table('users').where_eq('id', abigail).delete(ctx)!
	left := titles(db.table('posts').order_by('id').get[Post](ctx)!)
	check(left == ['Alpha', 'Charlie'], 'deleting a user cascades to her posts, leaving ${left}')!
	db.table('refunds').truncate(ctx)!
	check(db.table('refunds').insert_get_id(ctx, {
		'post_id': 2
		'amount':  1
	})! == 1, 'truncate resets the counter')!

	// --- changing tables
	schema.alter(ctx, 'users', fn (mut table schema.Blueprint) {
		table.integer('votes').default(0)
		table.rename_column('nickname', 'handle')
		table.string('bio').nullable().index()
	})!
	check(schema.column_names(ctx, 'users')! == ['id', 'name', 'email', 'handle', 'created_at', 'updated_at',
		'votes', 'bio'], 'alter adds and renames columns: ${schema.column_names(ctx, 'users')!}')!
	schema.alter(ctx, 'users', fn (mut table schema.Blueprint) {
		table.drop_index('users_bio_index')
		table.drop_column('bio')
	})!
	check(!schema.has_column(ctx, 'users', 'bio')!, 'drop_column')!
	schema.rename(ctx, 'refunds', 'repayments')!
	check(schema.has_table(ctx, 'repayments')! && !schema.has_table(ctx, 'refunds')!, 'rename')!
	schema.drop(ctx, 'repayments')!
	schema.drop_if_exists(ctx, 'repayments')!
	schema.drop_all_tables(ctx)!
	check(schema.table_names(ctx)! == [], 'drop_all_tables leaves nothing')!
}
