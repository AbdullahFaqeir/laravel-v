module gosuite

import context
import laravel.db

fn join_cases() []Case {
	return [
		Case{'joins and subqueries as sources and columns', joins_and_subqueries},
		Case{'exists and subquery comparisons', exists_and_subqueries},
		Case{'having filters groups by aggregates', having_filters},
		Case{'ordering by lists, randomly and again', ordering_by_lists},
		Case{'parse_direction rejects anything but asc and desc', parse_direction},
	]
}

struct NameTitle {
	name  string
	title ?string
}

struct BestRow {
	name string
	most i64
}

struct AllRow {
	name string
	most ?i64
}

struct CountRow {
	name        string
	posts_count i64
}

fn abigail(ctx context.Context) !i64 {
	return insert(ctx, 'dbtest_users', {
		'name':  'Abigail'
		'email': 'abigail@laravel.com'
	})
}

fn joins_and_subqueries(ctx context.Context) ! {
	abigail(ctx)!
	users := db.table('dbtest_users')
	posts := db.table('dbtest_posts')

	got := posts.right_join('dbtest_users', 'dbtest_users.id', '=', 'dbtest_posts.user_id').select('dbtest_users.name',
		'dbtest_posts.title').order_by('dbtest_users.id').order_by('dbtest_posts.id').get[NameTitle](ctx)!
	check(got.len == 4 && got[3].name == 'Abigail' && got[3].title == none, "RightJoin read ${got}, want Taylor's three posts and Abigail with none")!

	n := users.cross_join('dbtest_posts').count(ctx)!
	check(n == 6, 'CrossJoin counted ${n}, want 2 users × 3 posts')!

	popular := users.join_on('dbtest_posts as p', fn (q db.Query) db.Query {
		return q.where_column('p.user_id', '=', 'dbtest_users.id').where('p.votes', '>', 50)
	}).order_by('p.votes').pluck[string](ctx, 'p.title')!
	check(popular == ['Popular', 'Draft'], 'JoinOn read ${popular}, want the posts with more than 50 votes')!

	everyone := users.left_join_on('dbtest_posts as p', fn (q db.Query) db.Query {
		return q.where_column('p.user_id', '=', 'dbtest_users.id').where('p.title', '=', 'Hello')
	}).select('name', 'p.title').order_by('dbtest_users.id').get[NameTitle](ctx)!
	check(everyone.len == 2 && everyone[0].title or { '' } == 'Hello' && everyone[1].title == none,
		'LeftJoinOn read ${everyone}, want Taylor with Hello and Abigail with none')!

	if _ := users.join_on('dbtest_posts', fn (q db.Query) db.Query {
		return q
	}).count(ctx)
	{
		return error('a JoinOn without a condition counted, want an error')
	}

	most := posts.select('user_id').select_raw('max(votes) as most').group_by('user_id')
	best := users.join_sub(most, 'most', 'most.user_id', '=', 'dbtest_users.id').select('name',
		'most.most').get[BestRow](ctx)!
	check(best.len == 1 && best[0].name == 'Taylor' && best[0].most == 500, 'JoinSub read ${best}, want Taylor with 500')!
	all := users.left_join_sub(most, 'most', 'most.user_id', '=', 'dbtest_users.id').select('name',
		'most.most').order_by('name').get[AllRow](ctx)!
	check(all.len == 2 && all[0].most == none && all[1].most or { 0 } == 500, 'LeftJoinSub read ${all}, want Abigail without a most and Taylor with 500')!

	totals := posts.select('user_id').select_raw('sum(votes) as total').group_by('user_id')
	big := db.table_sub(totals, 'totals').where('total', '>', 600).pluck[i64](ctx, 'user_id')!
	check(big.len == 1, "TableSub read ${big}, want Taylor's id")!
	if _ := db.table_sub(totals, 'totals').delete(ctx) {
		return error('a delete from a subquery ran, want an error')
	}

	counted := posts.select_raw('count(*)').where_column('dbtest_posts.user_id', '=', 'dbtest_users.id')
	counts := users.select('name').select_sub(counted, 'posts_count').order_by('id').get[CountRow](ctx)!
	check(counts.len == 2 && counts[0].posts_count == 3 && counts[1].posts_count == 0,
		'SelectSub read ${counts}, want 3 for Taylor and 0 for Abigail')!
}

fn exists_and_subqueries(ctx context.Context) ! {
	abigail(ctx)!
	users := db.table('dbtest_users')
	authored := db.table('dbtest_posts').where_column('dbtest_posts.user_id', '=', 'dbtest_users.id')

	same_names(ctx, users.where_exists(authored), ['Taylor'], 'WhereExists')!
	same_names(ctx, users.where_not_exists(authored), ['Abigail'], 'WhereNotExists')!
	same_names(ctx, users.where_exists(authored.where('votes', '>', 400)), ['Taylor'],
		'WhereExists with a value')!

	most := db.table('dbtest_posts').select_raw('max(votes)').where_column('dbtest_posts.user_id',
		'=', 'dbtest_users.id')
	same_names(ctx, users.where_sub(most, '>=', 500), ['Taylor'], 'WhereSub')!
	same_names(ctx, users.where_sub(most, '=', db.null), ['Abigail'], 'WhereSub with nil')!
}

fn authors(ctx context.Context, q db.Query, want int, what string) ! {
	ids := q.pluck[i64](ctx, 'user_id') or { return error('${what}: ${err.msg()}') }
	if ids.len != want {
		return error('${what}: ${ids.len} groups, want ${want}')
	}
}

fn having_filters(ctx context.Context) ! {
	other := abigail(ctx)!
	insert(ctx, 'dbtest_posts', {
		'user_id': other
		'title':   'First'
		'votes':   700
	})!
	by_user := db.table('dbtest_posts').select('user_id').group_by('user_id').order_by('user_id')

	authors(ctx, by_user.having('count(*)', '=', 3), 1, 'count')!
	authors(ctx, by_user.having('sum(votes)', '>', 600), 2, 'sum')!
	authors(ctx, by_user.having('SUM( votes )', '>', 700), 0, 'sum above both')!
	authors(ctx, by_user.having('min(votes)', '>=', 700), 1, 'min')!
	authors(ctx, by_user.having('count(distinct title)', '>', 1), 1, 'count distinct')!
	authors(ctx, by_user.having('user_id', '=', other), 1, 'a grouped column')!
	authors(ctx, by_user.having('max(votes)', '=', 500).or_having('max(votes)', '=', 700),
		2, 'or')!

	if _ := by_user.having('sum(*)', '>', 1).count(ctx) {
		return error('sum(*) counted, want an error')
	}
}

fn ordering_by_lists(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	same(ctx, posts.in_order_of('title', 'Draft', 'Hello').order_by('id'), ['Draft', 'Hello', 'Popular'],
		'in order of')!
	same(ctx, posts.in_order_of('title').order_by_desc('id'), ['Draft', 'Popular', 'Hello'],
		'in order of nothing')!
	same(ctx, posts.in_order_of('published_at', db.null).order_by('id'), ['Draft', 'Hello', 'Popular'],
		'in order of null')!
	same(ctx, posts.latest('votes').reorder().order_by('title'), ['Draft', 'Hello', 'Popular'],
		'reorder')!
	same(ctx, posts.order_by('id').for_page(2, 2), ['Draft'], 'for page')!
	same(ctx, posts.order_by('id').for_page(0, 2), ['Hello', 'Popular'], 'for page zero')!
	same(ctx, posts.order_by_direction('votes', .desc), ['Draft', 'Popular', 'Hello'],
		'direction')!

	got := titles(ctx, posts.in_random_order())!
	check(got.len == 3, 'InRandomOrder read ${got}, want every post')!
}

fn parse_direction(_ context.Context) ! {
	for input, want in {
		'asc':  db.Direction.asc
		'DESC': db.Direction.desc
		'Desc': db.Direction.desc
	} {
		got := db.parse_direction(input)!
		check(got == want, 'ParseDirection(${input}) = ${got}, want ${want}')!
	}
	for input in ['', 'descending', 'desc;drop table users', ' asc'] {
		if _ := db.parse_direction(input) {
			return error('ParseDirection("${input}") read a direction, want a DirectionError')
		} else {
			if err is db.DirectionError {
				check(err.code() == 400, 'the DirectionError answers with ${err.code()}, want 400')!
			} else {
				return error('ParseDirection("${input}") = ${err.msg()}, want a DirectionError')
			}
		}
	}
}
