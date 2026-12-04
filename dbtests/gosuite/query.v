module gosuite

import context
import time
import laravel.db

fn query_cases() []Case {
	return [
		Case{'scoped keeps an or among the conditions it adds', scoped_keeps_an_or},
		Case{'nested scopes preserve conditions and outer visibility', nested_scopes},
		Case{'unions combine rows under the first query\'s order and limit', unions},
		Case{'date clauses compare parts', date_clauses},
		Case{'count distinct and insert using', count_distinct_and_insert_using},
		Case{'inserts and truncates on an aliased table', aliased_table},
	]
}

fn draft_or_popular(q db.Query) db.Query {
	return q.where('title', '=', 'Draft').or_where('votes', '=', 99)
}

fn only_published(q db.Query) db.Query {
	return q.where_not_null('published_at')
}

fn has_votes(q db.Query) db.Query {
	return q.where('votes', '>', 0)
}

fn scoped_keeps_an_or(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	same(ctx, posts.scope(draft_or_popular).where_not_null('published_at'), ['Popular'],
		'a condition after the scope')!
	same(ctx, posts.where('votes', '<', 100).scope(draft_or_popular), ['Popular'], 'a condition before the scope')!
}

fn nested_scopes(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	draft_or_hello := posts.where('title', '=', 'Draft').or_where('title', '=', 'Hello')

	same(ctx, draft_or_hello.scope(fn (q db.Query) db.Query {
		return q.scope(only_published).where('votes', '>', 0)
	}), ['Hello'], 'inner scope followed by condition')!
	same(ctx, draft_or_hello.scope(fn (q db.Query) db.Query {
		return q.scope(only_published).scope(has_votes)
	}), ['Hello'], 'composed inner scopes')!
	same(ctx, posts.where('title', '=', 'Hello').or_where('votes', '=', 12).or_where('votes',
		'=', 0).scope(fn (q db.Query) db.Query {
		return q.scope(only_published).or_where('title', '=', 'Draft')
	}), ['Hello'], 'inner scope followed by or after three top-level conditions')!
	same(ctx, draft_or_hello.scope(fn (q db.Query) db.Query {
		return q.where('votes', '<', 100).scope(has_votes)
	}), ['Hello'], 'condition before inner scope')!
	same(ctx, posts.where('votes', '<', 100).scope(fn (q db.Query) db.Query {
		return q.where('title', '=', 'Hello').or_where('title', '=', 'Draft').scope(has_votes)
	}), ['Hello'], 'or inside outer scope before inner scope')!
	same(ctx, posts.where_not_null('published_at').scope(fn (q db.Query) db.Query {
		return q.order_by_desc('votes').limit(1)
	}), ['Popular'], 'scope adding only order and limit preserves prior wheres')!
	same(ctx, posts.where_not_null('published_at').scope(fn (q db.Query) db.Query {
		return q.where_in_sub('votes', q.select_raw('max(votes)'))
	}), ['Popular'], 'subquery derived from q inside scope keeps outer wheres')!
	same(ctx, posts.select('title').where('title', '=', 'Draft').or_where('title', '=',
		'Popular').scope(fn (q db.Query) db.Query {
		return q.where('votes', '=', 99).union(q.where('votes', '<', 100))
	}).order_by('title'), ['Popular'], 'union derived from q inside scope keeps outer wheres and groups prior OR')!
	same(ctx, posts.where_not_null('published_at').scope(fn (_ db.Query) db.Query {
		return db.table('dbtest_posts').where('votes', '>', 50)
	}), ['Popular'], 'scope returning a fresh query preserves outer wheres')!

	failed := posts.where('votes', '~~', 1).scope(fn (_ db.Query) db.Query {
		return db.table('dbtest_posts').where('votes', '>', 50)
	})
	if _ := failed.count(ctx) {
		return error('scope returning a fresh query dropped an earlier error')
	}
}

struct PostVotes {
	title string
	votes i64
}

fn unions(ctx context.Context) ! {
	posts := db.table('dbtest_posts').select('title', 'votes')
	few := posts.where('votes', '<', 20)
	many := posts.where('votes', '>', 400)

	mut got := few.union(many).order_by_desc('votes').get[PostVotes](ctx)!
	check(got.len == 2 && got[0].title == 'Draft' && got[1].title == 'Hello', 'Union read ${got}, want Draft then Hello')!

	got = few.union(many).order_by('votes').limit(1).get[PostVotes](ctx)!
	check(got.len == 1 && got[0].title == 'Hello', 'Limit on a union read ${got}, want Hello alone')!
	// The union's rows have no table, so MySQL refuses a table in its order.
	got = few.union(many).order_by_desc('dbtest_posts.votes').get[PostVotes](ctx)!
	check(got.len == 2 && got[0].title == 'Draft', 'a union ordered by a qualified column read ${got}, want Draft first')!

	all := db.table('dbtest_posts').select('title')
	mut count := all.union(all).count(ctx)!
	check(count == 3, 'Union with itself counts ${count}, want 3 distinct rows')!
	count = all.union_all(all).count(ctx)!
	check(count == 6, 'UnionAll with itself counts ${count}, want 6')!
	check(few.union(many).exists(ctx)!, 'Exists on a union = false, want true')!

	dialect := db.dialect_of(ctx)!
	if _, _ := few.union(many).lock_for_update().to_sql(dialect) {
		return error('a locked union compiled, want an error')
	}
}

fn date_clauses(ctx context.Context) ! {
	posts := db.table('dbtest_posts').order_by('id')
	none_of_them := []string{}
	both := ['Hello', 'Popular']
	same(ctx, posts.where_date('published_at', '=', '2026-11-10'), both, 'date as text')!
	same(ctx, posts.where_date('published_at', '=', time.new(
		year:   2026
		month:  11
		day:    10
		hour:   23
		minute: 59
	)), both, 'date from a time')!
	same(ctx, posts.where_date('published_at', '<', '2026-11-10'), none_of_them, 'date before')!
	same(ctx, posts.where_time('published_at', '>=', '12:00:00'), both, 'time')!
	same(ctx, posts.where_time('published_at', '>', '12:00:00'), none_of_them, 'time after')!
	same(ctx, posts.where_year('published_at', '=', 2026), both, 'year')!
	same(ctx, posts.where_month('published_at', '=', 11), both, 'month')!
	same(ctx, posts.where_month('published_at', '=', 10), none_of_them, 'another month')!
	same(ctx, posts.where_day('published_at', '>', 9), both, 'day')!
}

fn count_distinct_and_insert_using(ctx context.Context) ! {
	other := insert(ctx, 'dbtest_users', {
		'name':  'Abigail'
		'email': 'abigail@laravel.com'
	})!
	insert(ctx, 'dbtest_posts', {
		'user_id': other
		'title':   'Second'
		'votes':   12
	})!

	posts := db.table('dbtest_posts')
	mut count := posts.count_distinct(ctx, 'user_id')!
	check(count == 2, 'CountDistinct(user_id) = ${count}, want 2')!
	count = posts.count_distinct(ctx, 'votes')!
	check(count == 3, 'CountDistinct(votes) = ${count}, want 3')!
	count = posts.distinct().select('votes').count_distinct(ctx, 'votes')!
	check(count == 3, 'CountDistinct on a distinct query = ${count}, want 3')!

	popular := posts.select('user_id', 'title', 'votes').where('votes', '>', 90)
	mut n := posts.insert_using(ctx, ['user_id', 'title', 'votes'], popular)!
	check(n == 2, 'InsertUsing inserted ${n}, want 2')!
	same(ctx, posts.where('votes', '>', 90).order_by('title'), ['Draft', 'Draft', 'Popular', 'Popular'],
		'titles after InsertUsing')!

	every := posts.select_raw('id + 100, user_id, title, body, votes, published_at').where('title',
		'=', 'Hello')
	n = posts.insert_using(ctx, []string{}, every)!
	check(n == 1, 'InsertUsing without columns inserted ${n}, want 1')!
	count = posts.where('title', '=', 'Hello').count(ctx)!
	check(count == 2, 'there are ${count} posts titled Hello, want 2')!
}

fn aliased_table(ctx context.Context) ! {
	users := db.table('dbtest_users as u')
	users.insert(ctx, {
		'name':  'Abigail'
		'email': 'abigail@laravel.com'
	})!
	users.insert_get_id(ctx, {
		'name':  'Jess'
		'email': 'jess@laravel.com'
	})!
	n := users.insert_or_ignore(ctx, [
		{
			'name':  'Again'
			'email': 'jess@laravel.com'
		},
	])!
	check(n == 0, 'InsertOrIgnore inserted ${n}, want 0')!
	users.upsert(ctx, [
		{
			'name':  'Taylor Otwell'
			'email': 'taylor@laravel.com'
		},
	], ['email'], none)!
	nuno := db.table('dbtest_users').select_raw("'Nuno', 'nuno@laravel.com'").limit(1)
	users.insert_using(ctx, ['name', 'email'], nuno)!
	people := users.order_by('u.name').pluck[string](ctx, 'u.name')!
	check(people == ['Abigail', 'Jess', 'Nuno', 'Taylor Otwell'], 'names are ${people}')!

	posts := db.table('dbtest_posts as p')
	posts.truncate(ctx)!
	insert(ctx, 'dbtest_posts', {
		'user_id': 1
		'title':   'First again'
	})!
	id := posts.value[i64](ctx, 'p.id')!
	check(id == 1, "after the truncate, the first post's id is ${id}, want 1")!
}
