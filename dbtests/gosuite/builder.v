module gosuite

import context
import laravel.db
import laravel.schema

fn builder_cases() []Case {
	return [
		Case{'raw queries bind question marks on every database', raw_queries},
		Case{'rows scan into structs by column names', rows_scan_into_structs},
		Case{'a field without a column fails a query that reads every column', field_without_column},
		Case{'limit_per limits each group of rows', limit_per},
		Case{'missing rows are NotFoundErrors', missing_rows},
		Case{'the builder filters, orders and aggregates', builder_filters},
		Case{"find and chunking keep the query's or_where", find_and_chunking_keep_or},
		Case{'the builder writes', builder_writes},
		Case{'updates set columns named with their table', qualified_updates},
		Case{'chunking by id survives deleting the rows it reads', chunking_survives_deletes},
		Case{'chunking a joined query by a qualified key', chunking_a_join},
		Case{"aggregates of joined rows read the named table's column", aggregates_of_joined_rows},
		Case{'reading a column the rows lack fails', reading_a_missing_column},
		Case{'skip_locked claims rows that no other transaction locked', skip_locked},
	]
}

fn raw_queries(ctx context.Context) ! {
	got := db.select[string](ctx, 'select title from dbtest_posts where votes > ? and title <> ? order by votes',
		10, 'Draft')!
	check(got == ['Hello', 'Popular'], 'titles are ${got}')!
	// A ? inside quotes isn't a placeholder.
	count := db.select_one[i64](ctx, "select count(*) from dbtest_posts where title <> 'why?' and votes > ?",
		10)!
	check(count == 3, 'counted ${count}, want 3')!
	// ?? is a literal question mark, such as PostgreSQL's jsonb ? operator.
	if db.dialect_of(ctx)! == .postgres {
		has := db.select_one[bool](ctx, 'select \'{"a": 1}\'::jsonb ?? ?', 'a')!
		check(has, 'jsonb ?? returned false, want true')!
	}
}

struct Renamed {
	heading string @[laravel.db.Column(name: 'title')]
	skipped string @[laravel.db.Skip]
}

struct Head {
	id    i64
	title string
}

struct Counts {
	votes i64
}

struct Embedded {
	Head
	Counts
}

fn rows_scan_into_structs(ctx context.Context) ! {
	posts := db.table('dbtest_posts').order_by('id').get[Post](ctx)!
	check(posts.len == 3, 'got ${posts.len} posts, want 3')!
	hello := posts[0]
	draft := posts[2]
	check(hello.title == 'Hello' && hello.votes == 12 && hello.user_id != 0 && hello.body == none,
		'Hello scanned as ${hello}')!
	if at := hello.published_at {
		check(at.unix() == published.unix(), "Hello's published_at is ${at}, want ${published}")!
	} else {
		return error("Hello's published_at is none")
	}
	check(draft.published_at == none, "the draft's null published_at scanned as a time")!

	renamed := db.table('dbtest_posts').where('title', '=', 'Popular').first[Renamed](ctx)!
	check(renamed.heading == 'Popular' && renamed.skipped == '', "scanned ${renamed}, want the named column only")!

	embedded := db.table('dbtest_posts').order_by('id').get[Embedded](ctx)!
	check(embedded.len == 3 && embedded[1].id == posts[1].id && embedded[1].title == 'Popular'
		&& embedded[1].votes == 99, "scanned ${embedded}, want the embedded structs' columns")!
}

struct Misspelled {
	id      i64
	title   string
	heading string
}

fn field_without_column(ctx context.Context) ! {
	mut message := failure(fn [ctx] () ! {
		db.table('dbtest_posts').order_by('id').get[Misspelled](ctx)!
	})
	check(message.contains('dbtest_posts has no column heading for Misspelled.heading'),
		'select * into a struct with an extra field returned `${message}`, want an error naming the field')!
	message = failure(fn [ctx] () ! {
		db.table('dbtest_posts').select('dbtest_posts.*').where('title', '=', 'Hello').first[Misspelled](ctx)!
	})
	check(message.contains('Misspelled.heading'), 'select posts.* into a struct with an extra field returned `${message}`')!

	rows := db.table('dbtest_posts').select('id', 'title').order_by('id').get[Misspelled](ctx)!
	check(rows.len == 3 && rows[0].title == 'Hello', 'a select that names its columns returned ${rows}')!
	row := db.select_one[Misspelled](ctx, 'select * from dbtest_posts where title = ?',
		'Hello')!
	check(row.title == 'Hello', 'raw SQL returned ${row}')!
}

fn limit_per(ctx context.Context) ! {
	// Hello and Popular share a published_at, and Draft has none.
	top := db.table('dbtest_posts').order_by_desc('votes').limit(1).limit_per('published_at')
	mut got := top.pluck[string](ctx, 'title')!
	got.sort()
	check(got == ['Draft', 'Popular'], 'the most voted post of each group is ${got}')!
	count := top.count(ctx)!
	check(count == 2, 'Count returned ${count}, want 2')!

	second := db.table('dbtest_posts').order_by_desc('votes').offset(1).limit_per('published_at').get[Head](ctx)!
	check(second.len == 1 && second[0].title == 'Hello', "the posts after each group's first are ${second}, want Hello")!
}

fn missing_rows(ctx context.Context) ! {
	if _ := db.table('dbtest_posts').find[Post](ctx, 999_999) {
		return error('a missing post was found')
	} else {
		if err is db.NotFoundError {
			check(err.code() == 404 && err.table == 'dbtest_posts', 'got ${err.msg()}, want a NotFoundError for dbtest_posts')!
		} else {
			return error('got ${err.msg()}, want a NotFoundError')
		}
		check(db.is_not_found(err), "db.is_not_found didn't match a NotFoundError")!
	}
	check(!db.is_not_found(error('other')), 'db.is_not_found matched an unrelated error')!

	if _ := db.table('dbtest_posts').where('votes', '>', 0).sole[Post](ctx) {
		return error('sole over three rows returned a row')
	} else {
		check(err is db.MultipleRowsError, 'sole over three rows returned ${err.msg()}, want a MultipleRowsError')!
	}
}

struct AuthorRow {
	name  string
	title string
}

fn builder_filters(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	got := posts.where_not_null('published_at').where_group(fn (q db.Query) db.Query {
		return q.where('votes', '>', 50).or_where('title', 'like', 'Hel%')
	}).order_by_desc('votes').pluck[string](ctx, 'title')!
	check(got == ['Popular', 'Hello'], 'titles are ${got}')!

	counts := {
		'published':      posts.where('published_at', '<>', db.null)
		'drafts':         posts.where('published_at', '=', db.null)
		'in':             posts.where_in('title', ['Hello', 'Draft'])
		'empty in':       posts.where_in('title', []string{})
		'empty not in':   posts.where_not_in('title', []string{})
		'between':        posts.where_between('votes', 12, 99)
		'raw between':    posts.where_between('votes', db.raw('? + 2', 10), db.raw('?', 99))
		'raw in':         posts.where_in('votes', [db.raw('? * 4', 3), db.Value(500)])
		'subquery':       posts.where_in_sub('user_id', db.table('dbtest_users').select('id').where('name',
			'=', 'Taylor'))
		'offset only':    posts.order_by('id').offset(1)
		'limit, offset':  posts.order_by('id').limit(2).offset(2)
		'limit zero':     posts.limit(0)
		'limit negative': posts.limit(-1)
		'limit, grouped': posts.select('user_id').group_by('user_id')
	}
	want := {
		'published':      2
		'drafts':         1
		'in':             2
		'empty in':       0
		'empty not in':   3
		'between':        2
		'raw between':    2
		'raw in':         2
		'subquery':       3
		'offset only':    2
		'limit, offset':  1
		'limit zero':     0
		'limit negative': 0
		'limit, grouped': 1
	}
	for name, q in counts {
		count := q.count(ctx) or { return error('${name}: ${err.msg()}') }
		check(count == want[name], '${name}: counted ${count}, want ${want[name]}')!
	}

	nothing := posts.order_by('id').limit(0).pluck[string](ctx, 'title')!
	check(nothing.len == 0, 'Limit(0) read ${nothing}, want no rows')!

	mut total := posts.where_not_null('published_at').sum[i64](ctx, 'votes')!
	check(total == 111, 'sum is ${total}, want 111')!
	total = posts.where('votes', '>', 1000).sum[i64](ctx, 'votes')!
	check(total == 0, 'sum of no rows is ${total}, want 0')!
	highest := posts.where('votes', '>', 1000).max[db.Value](ctx, 'votes')!
	check(highest.is_null(), 'max of no rows is ${highest}, want NULL')!

	joined := db.table('dbtest_posts as p').join('dbtest_users as u', 'u.id', '=', 'p.user_id').select('u.name',
		'p.title').where('p.votes', '=', 99).get[AuthorRow](ctx)!
	check(joined.len == 1 && joined[0].name == 'Taylor' && joined[0].title == 'Popular',
		'join returned ${joined}')!

	check(posts.where('title', '=', 'Draft').exists(ctx)!, 'Exists is false, want true')!

	message := failure(fn [ctx, posts] () ! {
		posts.where('votes', 'drop table', 1).count(ctx)!
	})
	check(message.contains("isn't an operator"), 'an unknown operator returned `${message}`, want an error naming it')!

	// PostgreSQL types the parameter as the integer column's type, so
	// the value must not lose its fraction on the way there.
	if below := posts.where('votes', '<', 12.5).count(ctx) {
		check(below == 1, 'votes < 12.5 counted ${below}, want 1 or an error')!
	}
}

fn find_and_chunking_keep_or(ctx context.Context) ! {
	unpopular := db.table('dbtest_posts').where('votes', '<', 50).or_where('votes', '>',
		400)
	mut got := []string{}
	mut pages := unpopular.chunk_by_id[Post](ctx, 1, 'id')
	for {
		page := pages.next()!
		if page.len == 0 {
			break
		}
		check(got.len <= 3, 'chunking read ${got} and more, want Hello and Draft')!
		got << page[0].title
	}
	check(got == ['Hello', 'Draft'], 'titles are ${got}')!

	popular := db.table('dbtest_posts').where('title', '=', 'Popular').first[Post](ctx)!
	if found := unpopular.find[Post](ctx, popular.id) {
		return error("Find of a row the query doesn't match returned ${found.title}")
	} else {
		check(err is db.NotFoundError, "Find of a row the query doesn't match returned ${err.msg()}, want a NotFoundError")!
	}
}

fn builder_writes(ctx context.Context) ! {
	users := db.table('dbtest_users')
	users.insert_many(ctx, [
		{
			'name':  'Abigail'
			'email': 'abigail@laravel.com'
		},
		{
			'name':  'Jess'
			'email': 'jess@laravel.com'
		},
	])!
	inserted := users.insert_or_ignore(ctx, [
		{
			'name':  'Again'
			'email': 'jess@laravel.com'
		},
		{
			'name':  'Nuno'
			'email': 'nuno@laravel.com'
		},
	])!
	check(inserted == 1, 'InsertOrIgnore inserted ${inserted}, want 1')!

	if _ := users.insert(ctx, {
		'name':  'Duplicate'
		'email': 'taylor@laravel.com'
	})
	{
		return error('a duplicate email was inserted')
	} else {
		check(db.is_unique_violation(err), 'a duplicate email returned ${err.msg()}, want a unique violation')!
	}

	users.upsert(ctx, [
		{
			'name':  'Taylor Otwell'
			'email': 'taylor@laravel.com'
		},
		{
			'name':  'Mohamed'
			'email': 'mohamed@laravel.com'
		},
	], ['email'], ['name'])!
	people := users.order_by('email').pluck[string](ctx, 'name')!
	check(people == ['Abigail', 'Jess', 'Mohamed', 'Nuno', 'Taylor Otwell'], 'names after the upsert are ${people}')!

	users.upsert(ctx, [
		{
			'name':  'Ignored'
			'email': 'taylor@laravel.com'
		},
	], ['email'], []string{})!
	name := users.where('email', '=', 'taylor@laravel.com').value[string](ctx, 'name')!
	check(name == 'Taylor Otwell', 'after an upsert with nothing to update, the name is ${name}')!

	mut changed := users.where('email', '=', 'jess@laravel.com').update(ctx, {
		'name': 'Jess'
	})!
	check(changed == 1, "an update that writes the row's own values counted ${changed}, want 1")!

	posts := db.table('dbtest_posts')
	changed = posts.where('title', '=', 'Hello').update(ctx, {
		'votes': db.raw('votes * ?', 2)
		'body':  'Hi'
	})!
	check(changed == 1, 'Update changed ${changed}, want 1')!
	posts.where('title', '=', 'Hello').increment(ctx, 'votes', 1)!
	hello := posts.where('title', '=', 'Hello').first[Post](ctx)!
	check(hello.votes == 25 && hello.body or { '' } == 'Hi', 'Hello is ${hello} after the update, want 25 votes and a body')!

	if _ := posts.order_by('id').limit(1).delete(ctx) {
		return error('a delete with a limit ran, want an error')
	}
	deleted := posts.where('published_at', '=', db.null).delete(ctx)!
	check(deleted == 1, 'Delete deleted ${deleted}, want 1')!
}

struct OptionRow {
	theme string
	size  i64
}

fn qualified_updates(ctx context.Context) ! {
	posts := db.table('dbtest_posts')
	posts.where('dbtest_posts.title', '=', 'Hello').update(ctx, {
		'dbtest_posts.votes': 1
	})!
	db.table('dbtest_posts as p').where('p.title', '=', 'Popular').increment(ctx, 'p.votes',
		1)!
	votes := posts.order_by('id').pluck[i64](ctx, 'votes')!
	check(votes == [i64(1), 100, 500], 'votes are ${votes}')!

	create(ctx, 'dbtest_options', fn (mut table schema.Blueprint) {
		table.id()
		table.json('options')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_options') or {}
	}
	options := db.table('dbtest_options as o')
	options.insert(ctx, {
		'options': '{"theme": "dark", "size": 3}'
	})!
	options.update(ctx, {
		'o.options->size': 4
		'options->theme':  'light'
	})!
	got := options.select('options->theme as theme', 'options->size as size').get[OptionRow](ctx)!
	check(got == [OptionRow{'light', 4}], 'options are ${got}')!
}

struct IdName {
	id   i64
	name string
}

fn chunking_survives_deletes(ctx context.Context) ! {
	users := db.table('dbtest_users')
	for name in ['a', 'b', 'c', 'd', 'e'] {
		users.insert(ctx, {
			'name':  name
			'email': name + '@example.com'
		})!
	}
	mut got := [][]string{}
	mut pages := users.where('email', 'like', '%@example.com').chunk_by_id[IdName](ctx,
		2, 'id')
	for {
		page := pages.next()!
		if page.len == 0 {
			break
		}
		for user in page {
			users.where('id', '=', user.id).delete(ctx)!
		}
		got << page.map(it.name)
	}
	check(got == [['a', 'b'], ['c', 'd'], ['e']], 'pages are ${got}')!
}

struct JoinedRow {
	id    i64
	title string
	name  string
}

fn chunking_a_join(ctx context.Context) ! {
	posts := db.table('dbtest_posts').join('dbtest_users', 'dbtest_users.id', '=', 'dbtest_posts.user_id').select('dbtest_posts.id',
		'dbtest_posts.title', 'dbtest_users.name')
	mut got := []string{}
	mut pages := posts.chunk_by_id_desc[JoinedRow](ctx, 2, 'dbtest_posts.id')
	for {
		page := pages.next()!
		if page.len == 0 {
			break
		}
		for post in page {
			got << post.title
		}
	}
	mut rows := posts.lazy_by_id[JoinedRow](ctx, 2, 'dbtest_posts.id')
	for rows.next()! {
		got << rows.row.title
	}
	check(got == ['Draft', 'Popular', 'Hello', 'Hello', 'Popular', 'Draft'], 'titles are ${got}')!
}

fn aggregates_of_joined_rows(ctx context.Context) ! {
	joined := joined_authors(ctx)!
	both := joined.select('dbtest_posts.id', 'dbtest_users.id')

	mut got := joined.select('dbtest_posts.id', 'dbtest_users.id as author').distinct().max[i64](ctx,
		'dbtest_users.id')!
	check(got == 50, 'distinct max of an aliased column = ${got}, want 50')!
	got = joined.select('dbtest_posts.id', 'dbtest_users.id as author').order_by('dbtest_posts.id').limit(2).max[i64](ctx,
		'dbtest_users.id')!
	check(got == 50, 'limited max = ${got}, want 50')!
	got = joined.select('dbtest_posts.id', 'dbtest_posts.votes as post_votes', 'dbtest_users.id').distinct().sum[i64](ctx,
		'dbtest_posts.votes')!
	check(got == 611, "distinct sum beside the other table's column = ${got}, want 611")!
	got = both.distinct().max[i64](ctx, 'dbtest_users.id')!
	check(got == 50, 'distinct max of a column both tables name = ${got}, want 50')!
	got = joined.distinct().max[i64](ctx, 'dbtest_users.id')!
	check(got == 50, 'distinct max of every column = ${got}, want 50')!
	got = both.distinct().count(ctx)!
	check(got == 3, 'distinct count of a column both tables name = ${got}, want 3')!
	got = joined.distinct().count(ctx)!
	check(got == 3, 'distinct count of every column = ${got}, want 3')!
	page := both.distinct().order_by('dbtest_posts.id').paginate[Post](ctx, pagination_of(1))!
	check(page.total() == 3, "distinct paginator's total = ${page.total()}, want 3")!

	unioned := both.where('dbtest_posts.id', '=', 1).union_all(both.where('dbtest_posts.id',
		'>', 1))
	united := unioned.order_by('dbtest_posts.id')
	writers := united.pluck[i64](ctx, 'dbtest_users.id')!
	check(writers == [i64(1), 50, 50], "a union's authors = ${writers}, want [1, 50, 50]")!
	last := unioned.order_by_desc('dbtest_posts.id').value[i64](ctx, 'dbtest_users.id')!
	check(last == 50, "a union's author = ${last}, want 50")!
	most := united.max[i64](ctx, 'dbtest_users.id')!
	check(most == 50, "a union's largest author = ${most}, want 50")!

	// Distinct rows of every column keep the posts that share votes.
	db.table('dbtest_posts').where('title', '=', 'Draft').update(ctx, {
		'votes': 12
	})!
	sum := joined.distinct().sum[i64](ctx, 'dbtest_posts.votes')!
	check(sum == 123, "the distinct joined rows' votes = ${sum}, want 123")!
}

fn reading_a_missing_column(ctx context.Context) ! {
	// pluck and value read only the column, so a select alias is gone.
	scored := db.table('dbtest_posts').select('title', 'votes as score')
	if scores := scored.pluck[string](ctx, 'score') {
		return error('Pluck of a missing column = ${scores}, want an error')
	}
	if score := scored.value[string](ctx, 'score') {
		return error('Value of a missing column = ${score}, want an error')
	}
}

fn skip_locked(ctx context.Context) ! {
	if db.dialect_of(ctx)! == .sqlite {
		// SQLite locks the whole database, and has no rows to skip.
		return
	}
	mut first := db.begin(ctx)!
	defer {
		first.rollback() or {}
	}
	claimed := db.table('dbtest_posts').order_by('id').limit(1).skip_locked().pluck[string](first.context(),
		'title')!
	check(claimed == ['Hello'], 'the first transaction claimed ${claimed}, want Hello')!
	mut second := db.begin(ctx)!
	defer {
		second.rollback() or {}
	}
	next := db.table('dbtest_posts').order_by('id').limit(1).skip_locked().pluck[string](second.context(),
		'title')!
	check(next == ['Popular'], 'the second transaction claimed ${next}, want Popular, past the locked Hello')!
	if _ := db.table('dbtest_posts').order_by('id').no_wait().first[Post](second.context()) {
		return error('no_wait on the locked Hello read a row, want a lock timeout')
	} else {
		check(db.failure_of(err) == .lock_timeout, 'no_wait on the locked Hello returned ${err.msg()}, want a lock timeout')!
	}
}
