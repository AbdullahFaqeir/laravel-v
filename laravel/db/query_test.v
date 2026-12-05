module main

import context
import laravel.db
import laravel.db.sqlite

struct Post {
	id           i64
	user_id      i64
	title        string
	votes        int
	featured     bool
	published_at ?string
}

struct Line {
	id       i64
	name     string
	refunded ?i64
}

fn setup() context.Context {
	d := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	) or { panic(err) }
	mut bg := context.background()
	ctx := db.with_database(bg, d)
	db.unprepared(ctx, '
		create table users (id integer primary key autoincrement, name text not null, email text unique);
		create table posts (id integer primary key autoincrement, user_id integer not null, title text not null, votes integer not null default 0, featured integer not null default 0, published_at text);
		create table refunds (id integer primary key, post_id integer not null, amount integer not null);
	') or { panic(err) }
	db.table('users').insert_many(ctx, [
		{
			'name':  'Taylor'
			'email': 'taylor@example.com'
		},
		{
			'name':  'Abigail'
			'email': 'abigail@example.com'
		},
	]) or { panic(err) }
	posts := [
		['Alpha', '10', '1', '2026-01-01'],
		['Bravo', '150', '0', '2026-02-01'],
		['Charlie', '300', '1', ''],
		['delta', '75', '0', '2026-03-01'],
	]
	for i, p in posts {
		db.table('posts').insert(ctx, {
			'user_id':      i % 2 + 1
			'title':        p[0]
			'votes':        p[1].int()
			'featured':     p[2] == '1'
			'published_at': if p[3] == '' { db.null } else { db.Value(p[3]) }
		}) or { panic(err) }
	}
	return ctx
}

fn titles(posts []Post) []string {
	return posts.map(it.title)
}

fn sql(q db.Query, dialect db.Dialect) string {
	stmt, _ := q.to_sql(dialect) or { return 'error: ${err.msg()}' }
	return stmt
}

fn test_reads() {
	ctx := setup()
	popular := db.table('posts').where_gt('votes', 100).where_not_null('published_at').order_by_desc('votes').limit(10).get[Post](ctx)!
	assert titles(popular) == ['Bravo']
	assert db.table('posts').count(ctx)! == 4
	assert db.table('posts').find[Post](ctx, 3)!.title == 'Charlie'
	assert db.table('posts').where_eq('title', 'Alpha').first[Post](ctx)!.votes == 10
	assert db.table('posts').where_eq('title', 'Alpha').sole[Post](ctx)!.id == 1
	assert db.table('users').where_eq('name', 'Taylor').value[string](ctx, 'email')! == 'taylor@example.com'
	assert db.table('posts').where_eq('featured', true).order_by('id').pluck[string](ctx, 'title')! == [
		'Alpha',
		'Charlie',
	]
	assert db.table('posts').where_gt('votes', 1000).exists(ctx)! == false
	assert db.table('posts').where_gt('votes', 200).exists(ctx)!
	// a column that may be NULL reads as a db.Value
	assert db.table('posts').where_eq('id', 3).value[db.Value](ctx, 'published_at')!.is_null()
}

fn test_missing_and_multiple_rows() {
	ctx := setup()
	db.table('posts').find[Post](ctx, 99) or {
		assert db.is_not_found(err) && err.code() == 404
		assert err.msg() == 'No query results for `posts` with the key `99`.'
		db.table('posts').sole[Post](ctx) or {
			assert err is db.MultipleRowsError
			return
		}
	}
	assert false
}

fn test_conditions() {
	ctx := setup()
	q := db.table('posts').order_by('id')
	assert titles(q.where('votes', '>=', 150).get[Post](ctx)!) == ['Bravo', 'Charlie']
	assert titles(q.where_ne('user_id', 1).get[Post](ctx)!) == ['Bravo', 'delta']
	assert titles(q.where_le('votes', 10).or_where_ge('votes', 300).get[Post](ctx)!) == ['Alpha', 'Charlie']
	assert titles(q.where_in('id', [1, 4]).get[Post](ctx)!) == ['Alpha', 'delta']
	assert titles(q.where_in('title', []string{}).get[Post](ctx)!) == []
	assert q.where_not_in('title', []string{}).count(ctx)! == 4
	assert titles(q.where_not_in('title', ['Alpha', 'Bravo']).get[Post](ctx)!) == ['Charlie', 'delta']
	assert titles(q.where_between('votes', 50, 200).get[Post](ctx)!) == ['Bravo', 'delta']
	assert titles(q.where_not_between('votes', 50, 200).get[Post](ctx)!) == ['Alpha', 'Charlie']
	assert titles(q.where_null('published_at').get[Post](ctx)!) == ['Charlie']
	assert titles(q.where('published_at', '=', db.null).get[Post](ctx)!) == ['Charlie']
	assert q.where('published_at', '<>', db.null).count(ctx)! == 3
	assert titles(q.where_raw('votes % ? = 0', 150).get[Post](ctx)!) == ['Bravo', 'Charlie']
	assert titles(q.where_column('votes', '>', 'user_id').where_lt('votes', 100).get[Post](ctx)!) == [
		'Alpha',
		'delta',
	]
	// where_like chooses whether case matters, the same on every database
	assert titles(q.where_like('title', 'D%', false).get[Post](ctx)!) == ['delta']
	assert titles(q.where_like('title', 'D%', true).get[Post](ctx)!) == []
	assert titles(q.where_like('title', 'd_lt%', true).get[Post](ctx)!) == ['delta']
	assert q.where_not_like('title', '%a%', false).count(ctx)! == 0
}

fn test_groups_when_and_immutability() {
	ctx := setup()
	published := db.table('posts').where_not_null('published_at')
	grouped := published.where_group(fn (q db.Query) db.Query {
		return q.where_eq('featured', true).or_where_ge('votes', 100)
	})
	assert sql(grouped, .postgres) == 'select * from "posts" where "published_at" is not null and ("featured" = $1 or "votes" >= $2)'
	assert titles(grouped.order_by('id').get[Post](ctx)!) == ['Alpha', 'Bravo']
	// building on a stored query never changes it, or its siblings
	a := published.where_eq('user_id', 1)
	b := published.where_eq('user_id', 2)
	assert published.count(ctx)! == 3
	assert a.count(ctx)! == 1 && b.count(ctx)! == 2
	title := 'bravo'
	searched := db.table('posts').when(title != '', fn [title] (q db.Query) db.Query {
		return q.where_like('title', '%${title}%', false)
	}).when(false, fn (q db.Query) db.Query {
		return q.where_eq('id', 0)
	})
	assert titles(searched.get[Post](ctx)!) == ['Bravo']
}

fn test_ordering_limits_aggregates_and_joins() {
	ctx := setup()
	assert titles(db.table('posts').order_by_desc('votes').limit(2).offset(1).get[Post](ctx)!) == [
		'Bravo',
		'delta',
	]
	assert titles(db.table('posts').order_by('id').offset(3).get[Post](ctx)!) == ['delta']
	assert titles(db.table('posts').latest('published_at').reorder().oldest('id').limit(1).get[Post](ctx)!) == [
		'Alpha',
	]
	assert db.table('posts').in_random_order().count(ctx)! == 4
	assert db.table('posts').sum[i64](ctx, 'votes')! == 535
	assert db.table('posts').max[i64](ctx, 'votes')! == 300
	assert db.table('posts').min[i64](ctx, 'votes')! == 10
	assert db.table('posts').where_eq('user_id', 2).avg[f64](ctx, 'votes')! == 112.5
	assert db.table('posts').where_gt('votes', 9999).max[db.Value](ctx, 'votes')!.is_null()
	// counting a limited or grouped query counts the rows it would return
	assert db.table('posts').limit(3).count(ctx)! == 3
	assert db.table('posts').group_by('user_id').count(ctx)! == 2
	assert db.table('posts').select('user_id').distinct().count(ctx)! == 2
	busy := db.table('posts').select('user_id').group_by('user_id').having_raw('sum(votes) > ?',
		200).pluck[i64](ctx, 'user_id')!
	assert busy == [i64(1), 2]

	db.table('refunds').insert(ctx, {
		'post_id': 2
		'amount':  40
	})!
	lines := db.table('posts as p').join('users as u', 'u.id', '=', 'p.user_id').left_join('refunds as r',
		'r.post_id', '=', 'p.id').select('p.id', 'u.name', 'r.amount as refunded').order_by('p.id').limit(2).get[Line](ctx)!
	assert lines[0].name == 'Taylor' && lines[0].refunded == none
	assert lines[1].name == 'Abigail' && lines[1].refunded or { 0 } == 40
}

fn test_writes() {
	ctx := setup()
	id := db.table('posts').insert_get_id(ctx, {
		'user_id': 1
		'title':   'Echo'
	})!
	assert id == 5
	assert db.table('posts').where_eq('id', 5).update(ctx, {
		'title': 'Echo!'
		'votes': db.raw('votes + ?', 7)
	})! == 1
	db.table('posts').where_eq('id', 5).increment(ctx, 'votes', 3)!
	db.table('posts').where_eq('id', 5).decrement(ctx, 'votes', 1)!
	echo := db.table('posts').find[Post](ctx, 5)!
	assert echo.title == 'Echo!' && echo.votes == 9
	mut extra := []db.Values{}
	for name in ['Dup:taylor@example.com', 'Jess:jess@example.com'] {
		extra << db.row({
			'name':  name.all_before(':')
			'email': name.all_after(':')
		})
	}
	assert db.table('users').insert_or_ignore(ctx, extra)! == 1
	db.table('users').update_or_insert(ctx, {
		'email': 'jess@example.com'
	}, {
		'name': 'Jessica'
	})!
	db.table('users').update_or_insert(ctx, {
		'email': 'new@example.com'
	}, {
		'name': 'New'
	})!
	assert db.table('users').order_by('id').pluck[string](ctx, 'name')! == ['Taylor', 'Abigail', 'Jessica',
		'New']
	assert db.table('posts').where_lt('votes', 80).delete(ctx)! == 3
	assert db.table('posts').count(ctx)! == 2
	db.table('posts').truncate(ctx)!
	assert db.table('posts').count(ctx)! == 0
	// truncate reset the counter
	assert db.table('posts').insert_get_id(ctx, {
		'user_id': 1
		'title':   'Fresh'
	})! == 1
}

fn failure(action fn () !) string {
	action() or { return err.msg() }
	return ''
}

fn test_mistakes_are_reported_when_the_query_runs() {
	ctx := setup()
	assert failure(fn [ctx] () ! {
		db.table('posts').where('votes', '; drop table posts; --', 1).count(ctx)!
	}) == 'db: "; drop table posts; --" isn\'t an operator: use one of =, <>, !=, <, <=, >, >=, like, not like'
	assert failure(fn [ctx] () ! {
		db.table('posts').order_by('id').delete(ctx)!
	}).contains("an update or delete can't have joins, groups, an order, or a limit")
	assert failure(fn [ctx] () ! {
		db.table('posts').limit(1).update(ctx, {
			'votes': 0
		})!
	}).contains("an update or delete can't have")
	assert failure(fn [ctx] () ! {
		db.table('users').insert_many(ctx, [
			{
				'name': 'a'
			},
			{
				'email': 'b'
			},
		])!
	}) == 'db: every inserted row needs the same columns, but row 1 has no name'
	assert failure(fn [ctx] () ! {
		db.table('users').insert_many(ctx, [
			{
				'name': 'a'
			},
			{
				'name':  'b'
				'email': 'b'
			},
		])!
	}) == 'db: every inserted row needs the same columns, but row 1 has 2 and row 0 has 1'
	assert failure(fn [ctx] () ! {
		db.table('users').insert(ctx, db.Values(map[string]db.Value{}))!
	}) == 'db: an insert needs at least one column'
	// a column name can't break out of its quotes: it is one (unknown) name
	assert failure(fn [ctx] () ! {
		db.table('posts').where_eq('title" = "x" or "1', 'y').count(ctx)!
	}).contains('no such column')
	assert db.table('posts').count(ctx)! == 4
	// a misspelled column is an error, not a silent empty result
	assert failure(fn [ctx] () ! {
		db.table('posts').where_eq('titel', 'Alpha').count(ctx)!
	}).contains('no such column: titel')
	// a misspelled field fails loudly when the query reads every column
	assert failure(fn [ctx] () ! {
		db.table('posts').get[Misspelled](ctx)!
	}) == "db: posts has no column titel for Misspelled.titel: name the column with @[laravel.db.Column(name: 'column_name')], or mark a field that isn't a column @[laravel.db.Skip]"
	// and as loudly when no row matches, where there is no row to read
	assert failure(fn [ctx] () ! {
		db.table('posts').where_eq('id', -1).get[Misspelled](ctx)!
	}) == "db: posts has no column titel for Misspelled.titel: name the column with @[laravel.db.Column(name: 'column_name')], or mark a field that isn't a column @[laravel.db.Skip]"
	assert failure(fn [ctx] () ! {
		db.table('posts').find[Misspelled](ctx, -1)!
	}).starts_with('db: posts has no column titel for Misspelled.titel')
	// a query of some columns leaves the others out on purpose
	assert db.table('posts').select('id').where_eq('id', -1).get[Misspelled](ctx)!.len == 0
}

struct Misspelled {
	id    i64
	titel string
}

fn test_sql_for_each_dialect() {
	q := db.table('users as u').select('u.id', 'u.name as label').where_eq('u.active', true).where_in('u.role',
		['admin', 'editor']).order_by_desc('u.id').offset(20)
	assert sql(q, .sqlite) == 'select "u"."id", "u"."name" as "label" from "users" as "u" where "u"."active" = ? and "u"."role" in (?, ?) order by "u"."id" desc limit -1 offset 20'
	assert sql(q, .postgres) == 'select "u"."id", "u"."name" as "label" from "users" as "u" where "u"."active" = $1 and "u"."role" in ($2, $3) order by "u"."id" desc offset 20'
	assert sql(q, .mysql) == 'select `u`.`id`, `u`.`name` as `label` from `users` as `u` where `u`.`active` = ? and `u`.`role` in (?, ?) order by `u`.`id` desc limit 18446744073709551615 offset 20'
	like := db.table('users').where_like('name', 'T%', false).where_not_like('code', 'X%', true)
	assert sql(like, .postgres) == 'select * from "users" where "name"::text ilike $1 and "code"::text not like $2'
	assert sql(like, .mysql) == 'select * from `users` where lower(`name`) like lower(?) and `code` not like ? collate utf8mb4_bin'
	assert sql(like, .sqlite) == 'select * from "users" where "name" like ? and "code" not glob ?'
	locked := db.table('accounts').where_eq('id', 1).lock_for_update()
	assert sql(locked, .postgres) == 'select * from "accounts" where "id" = $1 for update'
	assert sql(locked, .sqlite) == 'select * from "accounts" where "id" = ?'
	assert sql(db.table('t').shared_lock(), .mysql) == 'select * from `t` for share'
	assert sql(db.table('t').shared_lock(), .mariadb) == 'select * from `t` lock in share mode'
	assert sql(db.table('t').shared_lock(), .postgres) == 'select * from "t" for share'
	assert sql(db.table('t').in_random_order(), .mysql) == 'select * from `t` order by rand()'
	assert sql(db.table('we"ird'), .postgres) == 'select * from "we""ird"'
}
