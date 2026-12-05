module gosuite

import context
import time
import laravel.db
import laravel.validation

fn write_cases() []Case {
	return [
		Case{'relative dates compare with now when the query runs', relative_dates},
		Case{'null-safe comparisons and case-sensitive likes', null_safe_and_likes},
		Case{'update_or_insert updates the match or inserts one', update_or_insert},
		Case{'returning writes scan the rows they wrote', returning_writes},
		Case{"chunking in the query's order and backwards", chunking},
		Case{'cursor yields every row of one query', cursor_rows},
		Case{"count reads no columns it doesn't need", count_reads_no_columns},
		Case{'Sometimes values are unwrapped and omitted in writes', sometimes_in_writes},
	]
}

fn relative_dates(ctx context.Context) ! {
	now := time.utc()
	if now.add(-time.minute).day != now.day || now.add(time.minute).day != now.day {
		// Today is about to change, so today's rows are ambiguous.
		return
	}
	taylor := db.table('dbtest_users').value[i64](ctx, 'id')!
	insert(ctx, 'dbtest_posts', {
		'user_id':      taylor
		'title':        'Today'
		'published_at': now.add(-time.second)
	})!
	insert(ctx, 'dbtest_posts', {
		'user_id':      taylor
		'title':        'Soon'
		'published_at': now.add(48 * time.hour)
	})!
	posts := db.table('dbtest_posts').order_by('id')

	same(ctx, posts.where_past('published_at'), ['Hello', 'Popular', 'Today'], 'past')!
	same(ctx, posts.where_now_or_past('published_at'), ['Hello', 'Popular', 'Today'],
		'now or past')!
	same(ctx, posts.where_future('published_at'), ['Soon'], 'future')!
	same(ctx, posts.where_now_or_future('published_at'), ['Soon'], 'now or future')!
	same(ctx, posts.where_today('published_at'), ['Today'], 'today')!
	same(ctx, posts.where_before_today('published_at'), ['Hello', 'Popular'], 'before today')!
	same(ctx, posts.where_today_or_before('published_at'), ['Hello', 'Popular', 'Today'],
		'today or before')!
	same(ctx, posts.where_after_today('published_at'), ['Soon'], 'after today')!
	same(ctx, posts.where_today_or_after('published_at'), ['Today', 'Soon'], 'today or after')!
	same(ctx, posts.where_in_sub('id', db.table('dbtest_posts').select('id').where_future('published_at')),
		['Soon'], 'in a subquery')!

	_, args := posts.where_today('published_at').where_past('published_at').to_sql(db.dialect_of(ctx)!)!
	check(args.len == 2 && args[0].string_or('') == now.ymmdd(), "ToSQL bound ${args}, want today's date and the time")!
	bound := args[1]
	if bound is time.Time {
		check(!bound.is_local && bound.unix() >= now.unix(), 'ToSQL bound ${bound} for now, want the time in UTC when it ran')!
	} else {
		return error('ToSQL bound ${bound} for now, want a time')
	}
}

fn null_safe_and_likes(ctx context.Context) ! {
	posts := db.table('dbtest_posts').order_by('id')
	posts.reorder().where('title', '=', 'Hello').update(ctx, {
		'body': 'x'
	})!
	taylor := db.table('dbtest_users').value[i64](ctx, 'id')!
	insert(ctx, 'dbtest_posts', {
		'user_id': taylor
		'title':   'Why?'
	})!
	insert(ctx, 'dbtest_posts', {
		'user_id': taylor
		'title':   'Whyx'
	})!
	nothing := []string{}

	same(ctx, posts.where_distinct_from('body', 'x'), ['Popular', 'Draft', 'Why?', 'Whyx'],
		'distinct from a value')!
	same(ctx, posts.where_distinct_from('body', db.null), ['Hello'], 'distinct from null')!
	same(ctx, posts.where_not_distinct_from('body', 'x'), ['Hello'], 'not distinct from a value')!
	same(ctx, posts.where_not_distinct_from('body', db.null), ['Popular', 'Draft', 'Why?', 'Whyx'],
		'not distinct from null')!
	same(ctx, posts.where_like('title', 'hel%', false), ['Hello'], 'like ignores case')!
	same(ctx, posts.where_like('title', 'hel%', false).or_where_like('title', 'dra%',
		false), ['Hello', 'Draft'], 'or like ignores case')!
	same(ctx, posts.where_like('title', 'hel%', true).or_where_like('title', 'Dra%', true),
		['Draft'], 'or like with case')!
	same(ctx, posts.where_like('title', 'hel%', true), nothing, 'like with case')!
	same(ctx, posts.where_like('title', 'Hel_o', true), ['Hello'], 'like with the right case')!
	same(ctx, posts.where_not_like('title', '%o%', true), ['Draft', 'Why?', 'Whyx'], 'not like with case')!
	same(ctx, posts.where_not_like('title', '%H%', false), ['Popular', 'Draft'], 'not like ignores case')!
	same(ctx, posts.where_like('title', 'hel%', false).or_where_not_like('title', '%h%',
		false), ['Hello', 'Popular', 'Draft'], 'or not like ignores case')!
	same(ctx, posts.where_like('title', 'Why?', true), ['Why?'], 'a question mark is literal')!
	same(ctx, posts.where_like('title', 'Why*', true), nothing, 'a star is literal')!
}

struct UserSummary {
	name  string
	email string
}

fn update_or_insert(ctx context.Context) ! {
	users := db.table('dbtest_users')
	users.update_or_insert(ctx, {
		'email': 'taylor@laravel.com'
	}, {
		'name': 'Otwell'
	})!
	users.update_or_insert(ctx, {
		'email': 'jess@laravel.com'
	}, {
		'name': 'Jess'
	})!
	nothing := db.Values(map[string]db.Value{})
	users.update_or_insert(ctx, {
		'email': 'jess@laravel.com'
	}, nothing)!
	users.where('email', '=', 'joe@laravel.com').update_or_insert(ctx, nothing, {
		'email': 'joe@laravel.com'
		'name':  'Joe'
	})!

	got := users.select('name', 'email').order_by('id').get[UserSummary](ctx)!
	want := [UserSummary{'Otwell', 'taylor@laravel.com'}, UserSummary{'Jess', 'jess@laravel.com'},
		UserSummary{'Joe', 'joe@laravel.com'}]
	check(got == want, 'users are ${got}, want ${want}')!
}

struct IdRow {
	id i64
}

struct UserRow {
	id    i64
	name  string
	email string
}

fn returning_writes(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	users := db.table('dbtest_users')

	if dialect == .mysql {
		message := failure(fn [ctx, users] () ! {
			users.insert_returning[IdRow](ctx, {
				'name':  'Jess'
				'email': 'jess@laravel.com'
			})!
		})
		check(message.contains('MySQL'), 'InsertReturning on MySQL returned `${message}`, want an error that names MySQL')!
		return
	}

	jess := users.insert_returning[UserRow](ctx, {
		'name':  'Jess'
		'email': 'jess@laravel.com'
	})!
	check(jess.id != 0 && jess.name == 'Jess', 'InsertReturning scanned ${jess}, want Jess with an id')!

	ids := users.select('id').insert_many_returning[i64](ctx, [
		{
			'name':  'A'
			'email': 'a@laravel.com'
		},
		{
			'name':  'B'
			'email': 'b@laravel.com'
		},
	])!
	check(ids.len == 2 && ids[0] > jess.id, 'InsertReturning of several rows scanned ${ids}, want two new ids')!

	if dialect != .mariadb {
		renamed := users.where_in('id', ids).update_returning[UserRow](ctx, {
			'name': 'Renamed'
		})!
		check(renamed.len == 2 && renamed[0].name == 'Renamed', 'UpdateReturning scanned ${renamed}, want two renamed users')!
		nobody := users.where('id', '=', -1).update_returning[UserRow](ctx, {
			'name': 'Nobody'
		})!
		check(nobody.len == 0, 'UpdateReturning with no match returned ${nobody}, want no rows')!
	} else {
		message := failure(fn [ctx, users] () ! {
			users.where('id', '=', -1).update_returning[UserRow](ctx, {
				'name': 'Nobody'
			})!
		})
		check(message.contains('MariaDB has no returning clause for update statements'),
			'UpdateReturning on MariaDB returned `${message}`, want an error that names MariaDB')!
	}

	deleted := users.where('id', '=', jess.id).delete_returning[UserRow](ctx)!
	check(deleted.len == 1 && deleted[0] == jess, 'DeleteReturning scanned ${deleted}, want ${jess}')!
	n := users.where('id', '=', jess.id).count(ctx)!
	check(n == 0, 'Jess is still there: ${n}')!
}

fn string_pages(mut pages db.Pages[string]) ![][]string {
	mut out := [][]string{}
	for {
		page := pages.next()!
		if page.len == 0 {
			break
		}
		out << page
	}
	return out
}

fn post_pages(mut pages db.Pages[Post]) ![][]string {
	mut out := [][]string{}
	for {
		page := pages.next()!
		if page.len == 0 {
			break
		}
		out << page.map(it.title)
	}
	return out
}

fn chunking(ctx context.Context) ! {
	posts := db.table('dbtest_posts')

	mut by_votes := posts.select('title').order_by_desc('votes').chunk[string](ctx, 2)
	mut pages := string_pages(mut by_votes)!
	check(pages == [['Draft', 'Popular'], ['Hello']], 'Chunk pages are ${pages}')!

	mut within := posts.select('title').order_by('id').offset(1).limit(2).chunk[string](ctx,
		1)
	pages = string_pages(mut within)!
	check(pages == [['Popular'], ['Draft']], 'Chunk within a limit and offset read ${pages}')!

	mut unordered := posts.chunk[Post](ctx, 2)
	if _ := unordered.next() {
		return error('Chunk without an order yielded a page, want an error that asks for one')
	} else {
		check(err.msg().contains('order'), 'Chunk without an order yielded `${err.msg()}`, want an error that asks for one')!
	}

	mut backwards := posts.where('votes', '<', 400).or_where('title', '=', 'Draft').chunk_by_id_desc[Post](ctx,
		2, 'id')
	newest := post_pages(mut backwards)!
	check(newest == [['Draft', 'Popular'], ['Hello']], 'ChunkByIDDesc pages are ${newest}')!

	// The query's limit counts every page's rows, and its offset skips
	// rows before the first page only.
	mut limited := posts.limit(2).chunk_by_id[Post](ctx, 1, 'id')
	pages = post_pages(mut limited)!
	check(pages == [['Hello'], ['Popular']], 'ChunkByID with a limit read ${pages}')!
	mut skipped := posts.offset(1).chunk_by_id[Post](ctx, 1, 'id')
	pages = post_pages(mut skipped)!
	check(pages == [['Popular'], ['Draft']], 'ChunkByID with an offset read ${pages}')!
	mut both := posts.offset(1).limit(1).chunk_by_id[Post](ctx, 1, 'id')
	pages = post_pages(mut both)!
	check(pages == [['Popular']], 'ChunkByID with both read ${pages}')!

	mut lazy := []string{}
	mut rows := posts.lazy_by_id_desc[Post](ctx, 1, 'id')
	for rows.next()! {
		lazy << rows.row.title
		if lazy.len == 2 {
			break
		}
	}
	check(lazy == ['Draft', 'Popular'], 'LazyByIDDesc read ${lazy}')!
}

struct Missing {
	missing string
}

fn cursor_rows(ctx context.Context) ! {
	posts := db.table('dbtest_posts').order_by('id')

	mut got := []string{}
	mut every := posts.cursor[Post](ctx)!
	for every.next()! {
		got << every.row.title
	}
	check(got == ['Hello', 'Popular', 'Draft'], 'Cursor read ${got}')!

	mut votes := posts.select('votes').cursor[i64](ctx)!
	check(votes.next()! && votes.row == 12, 'Cursor of one column yielded ${votes.row}, want 12 first')!
	votes.close()
	n := posts.count(ctx)!
	check(n == 3, "after a broken loop, Count = ${n}: the cursor's connection wasn't released")!

	mut partial := db.table('dbtest_posts').select('title').cursor[Missing](ctx)!
	for partial.next()! {
	}
	if _ := db.table('dbtest_missing').cursor[Post](ctx) {
		return error('a cursor on a missing table yielded no error')
	}
}

fn count_reads_no_columns(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	// Both tables have an id, which MySQL refuses twice in a subquery.
	joined := posts.join('dbtest_users', 'dbtest_users.id', '=', 'dbtest_posts.user_id')
	mut count := joined.order_by('dbtest_posts.id').limit(2).count(ctx)!
	check(count == 2, 'Count of a limited join = ${count}, want 2')!
	count = posts.group_by('user_id').count(ctx)!
	check(count == 1, 'Count of a grouped query without a select = ${count}, want 1 group')!
}

fn sometimes_in_writes(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	changed := posts.where_eq('title', 'Hello').update(ctx, {
		'title': validation.Sometimes[string]{}.db_value()
		'votes': validation.Sometimes[int]{}.db_value()
	})!
	check(changed == 0, 'an empty update changed ${changed} rows, want 0')!
	posts.where_eq('title', 'Hello').update(ctx, {
		'title': validation.Sometimes[string]{
			value:   'Updated'
			present: true
		}.db_value()
		'votes': validation.Sometimes[int]{
			value:   999
			present: false
		}.db_value()
	})!
	votes := posts.where_eq('title', 'Updated').value[int](ctx, 'votes')!
	check(votes == 12, 'votes = ${votes}, want 12 (an absent Sometimes should not have written)')!
	posts.insert(ctx, {
		'user_id': 1
		'title':   validation.Sometimes[string]{
			value:   'Inserted'
			present: true
		}.db_value()
		'votes':   validation.Sometimes[int]{
			value:   7
			present: true
		}.db_value()
		'body':    validation.Sometimes[string]{}.db_value()
	})!
	got := posts.where_eq('title', 'Inserted').value[int](ctx, 'votes')!
	check(got == 7, 'inserted row votes = ${got}, want 7')!
}
