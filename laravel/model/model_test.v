module model

import context
import os
import time
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.event
import laravel.pagination
import laravel.schema
import laravel.validation
import laravel.validation.rule
import laravel.web

// These are the Go port's model_test.go tests of single models.

struct Post {
pub mut:
	id           i64
	title        string
	slug         string
	body         ?string
	votes        i64
	status       string @[laravel.db.Default]
	published_at ?time.Time
	created_at   time.Time
	updated_at   ?time.Time
}

fn (p Post) table_name() string {
	return 'modeltest_posts'
}

struct Ticket {
pub mut:
	id       i64
	priority i64 @[laravel.db.Default]
}

fn (t Ticket) table_name() string {
	return 'modeltest_tickets'
}

struct BlogPost {
	id i64
}

struct Category {
	id i64
}

const published = time.new(year: 2026, month: 11, day: 10, hour: 12)

// contexts returns a context for SQLite in memory, and for each server
// whose URL is set, with the tables the tests read and three posts: Hello
// (12 votes), Popular (99) and Draft (500, unpublished).
fn contexts() []context.Context {
	mut urls := ['sqlite::memory:']
	for variable in ['LARAVEL_TEST_POSTGRES_URL', 'LARAVEL_TEST_MYSQL_URL', 'LARAVEL_TEST_MARIADB_URL'] {
		if os.getenv(variable) != '' {
			urls << os.getenv(variable)
		}
	}
	mut out := []context.Context{}
	for url in urls {
		database := db.open(
			drivers:     [mysql.driver, postgres.driver, sqlite.driver]
			connections: {
				'default': db.Connection{
					url: url
				}
			}
		) or { panic(err) }
		mut bg := context.background()
		ctx := db.with_database(bg, database)
		mut id := 'integer primary key autoincrement'
		mut timestamp := 'datetime'
		dialect := db.dialect_of(ctx) or { panic(err) }
		if dialect == .postgres {
			id = 'bigserial primary key'
			timestamp = 'timestamp(6)'
		} else if dialect in [.mysql, .mariadb] {
			id = 'bigint unsigned auto_increment primary key'
			timestamp = 'datetime(6)'
		}
		for statement in ['drop table if exists modeltest_posts',
			"create table modeltest_posts (id ${id}, title varchar(255) not null, slug varchar(255) not null unique, body text null, votes integer not null default 0, status varchar(20) not null default 'draft', published_at ${timestamp} null, created_at ${timestamp} null, updated_at ${timestamp} null)",
			'drop table if exists modeltest_tickets',
			'create table modeltest_tickets (id ${id}, priority integer not null default 3)'] {
			db.exec(ctx, statement) or { panic(err) }
		}
		for one in [
			Post{
				title:        'Hello'
				slug:         'hello'
				votes:        12
				published_at: published
			},
			Post{
				title:        'Popular'
				slug:         'popular'
				votes:        99
				published_at: published
			},
			Post{
				title: 'Draft'
				slug:  'draft'
				votes: 500
			},
		] {
			mut post := one
			create(ctx, mut post) or { panic(err) }
		}
		out << ctx
	}
	return out
}

fn find_post(ctx context.Context, slug string) Post {
	return query[Post]().where('slug', '=', slug).first(ctx) or { panic(err) }
}

fn only_published(q Builder[Post]) Builder[Post] {
	return q.where_not_null('published_at')
}

fn test_tables_are_the_types_plural_snake_case_name() {
	assert table_of[BlogPost]() == 'blog_posts'
	assert table_of[Category]() == 'categories'
	assert table_of[Post]() == 'modeltest_posts'
	assert columns_of[Post]() == ['id', 'title', 'slug', 'body', 'votes', 'status', 'published_at',
		'created_at', 'updated_at']
}

fn test_queries_return_models() {
	for ctx in contexts() {
		posts := query[Post]().scope(only_published).order_by_desc('votes').get(ctx)!
		assert posts.map(it.title) == ['Popular', 'Hello']
		at := posts[0].published_at or { time.Time{} }
		assert at.unix() == published.unix() && posts[0].votes == 99 && posts[0].status == 'draft'

		grouped := query[Post]().where('votes', '>', 50).where_group(fn (q Builder[Post]) Builder[Post] {
			return q.where_null('published_at').or_where('title', '=', 'Popular')
		}).order_by('title').to_query().pluck[string](ctx, 'title')!
		assert grouped == ['Draft', 'Popular']

		first := query[Post]().latest('votes').first(ctx)!
		assert first.title == 'Draft'
		assert query[Post]().where('votes', '>=', 99).count(ctx)! == 2
		none_found := query[Post]().where('votes', '>', 1000).get(ctx)!
		assert none_found.len == 0
	}
}

fn test_missing_and_ambiguous_models_are_errors() {
	for ctx in contexts() {
		find[Post](ctx, 999_999) or {
			assert db.is_not_found(err)
			query[Post]().where('votes', '>', 10).sole(ctx) or {
				assert err is db.MultipleRowsError
				assert query[Post]().where('slug', '=', 'draft').sole(ctx)!.title == 'Draft'
				continue
			}
			assert false, 'sole returned one of several posts'
			continue
		}
		assert false, 'a missing post was found'
	}
}

fn test_create_reads_back_the_key_timestamps_and_defaults() {
	for ctx in contexts() {
		before := db.truncate(time.utc(), 6)
		mut post := Post{
			title: 'New'
			slug:  'new'
		}
		create(ctx, mut post)!
		assert post.id > find_post(ctx, 'draft').id, 'the new post has an id after the others'
		assert post.status == 'draft', "status is the column's default"
		updated := post.updated_at or { time.Time{} }
		assert post.created_at.unix_nano() >= before.unix_nano() && updated.unix_nano() == post.created_at.unix_nano()
		row := find_post(ctx, 'new')
		assert row.id == post.id && row.title == post.title && row.status == post.status
		assert row.created_at.unix_nano() == post.created_at.unix_nano(), 'the created post holds the time its row stores'

		// A default field that's set, and a timestamp that's set, are kept.
		mut imported := Post{
			title:      'Imported'
			slug:       'imported'
			status:     'published'
			created_at: published
		}
		create(ctx, mut imported)!
		kept := find_post(ctx, 'imported')
		kept_updated := kept.updated_at or { time.Time{} }
		assert kept.status == 'published' && kept.created_at.unix() == published.unix()
		assert kept_updated.unix_nano() >= before.unix_nano()
	}
}

fn test_create_with_every_column_defaulted_inserts_the_defaults() {
	for ctx in contexts() {
		mut ticket := Ticket{}
		create(ctx, mut ticket)!
		assert ticket.id != 0 && ticket.priority == 3
	}
}

fn test_update_writes_the_named_columns_and_reads_them_back() {
	for ctx in contexts() {
		mut post := find_post(ctx, 'hello')
		post.body = 'not saved'
		update(ctx, mut post, {
			'title': db.Value('Hi')
			'votes': db.raw('votes + ?', 2)
		})!
		assert post.title == 'Hi' && post.votes == 14 && post.body or { '' } == 'not saved', 'after update the post is ${post}'
		updated := post.updated_at or { time.Time{} }
		assert updated.unix() >= post.created_at.unix() - 1

		refresh(ctx, mut post)!
		assert post.title == 'Hi' && post.votes == 14 && post.body == none
	}
}

fn test_update_writes_only_the_columns_that_change() {
	for ctx in contexts() {
		mut post := find_post(ctx, 'hello')
		stamped := post.updated_at or { time.Time{} }
		// The same moment in another form, and the values it has: nothing
		// is written, so updated_at stays.
		update(ctx, mut post, {
			'title':        db.Value('Hello')
			'votes':        db.Value(12)
			'published_at': db.Value(published.utc_to_local())
			'body':         db.null
		})!
		unchanged := post.updated_at or { time.Time{} }
		assert unchanged.unix_nano() == stamped.unix_nano()
		update(ctx, mut post, {
			'title': db.Value('Hello')
			'votes': db.Value(13)
		})!
		assert find_post(ctx, 'hello').votes == 13

		update(ctx, mut post, {
			'nope': db.Value(1)
		}) or {
			assert err.msg().contains('Post has no column "nope": its columns are id, title, slug')
			continue
		}
		assert false, 'an update of a column the model lacks ran'
	}
}

fn test_increment_adds_in_the_database() {
	for ctx in contexts() {
		mut post := find_post(ctx, 'hello')
		mut stale := post
		increment(ctx, mut post, 'votes', 5)!
		decrement(ctx, mut stale, 'votes', 2)!
		assert post.votes == 17 && stale.votes == 15 && stale.updated_at != none

		changed := query[Post]().scope(only_published).increment(ctx, 'votes', 10)!
		assert changed == 2
		query[Post]().where('slug', '=', 'draft').decrement(ctx, 'votes', 100)!
		votes := query[Post]().order_by('id').to_query().pluck[i64](ctx, 'votes')!
		assert votes == [i64(25), 109, 400]
		assert find_post(ctx, 'draft').updated_at != none, "a query's decrement left updated_at unset"
	}
}

fn test_same_compares_the_models_keys() {
	for ctx in contexts() {
		hello := find_post(ctx, 'hello')
		assert same(hello, find_post(ctx, 'hello'))
		assert !same(hello, find_post(ctx, 'draft'))
		assert !same(Post{}, Post{}), 'two models without a key are not the same row'
	}
}

fn test_save_writes_every_column() {
	for ctx in contexts() {
		mut post := find_post(ctx, 'hello')
		created := post.created_at
		post.title = 'Saved'
		post.body = 'With a body'
		post.votes = 1
		post.published_at = none
		save(ctx, mut post)!
		row := find_post(ctx, 'hello')
		assert row.title == 'Saved' && row.body or { '' } == 'With a body' && row.votes == 1
		assert row.published_at == none && row.created_at.unix_nano() == created.unix_nano()
		assert row.updated_at != none

		mut unsaved := Post{
			title: 'No row'
			slug:  'no-row'
		}
		save(ctx, mut unsaved) or {
			assert err.msg().contains("this one's id is zero")
			continue
		}
		assert false, 'save wrote a model that has no row'
	}
}

fn test_deleted_models_are_not_found() {
	for ctx in contexts() {
		post := find_post(ctx, 'hello')
		delete(ctx, post)!
		find[Post](ctx, post.id) or {
			assert db.is_not_found(err)
			delete(ctx, post) or {
				assert db.is_not_found(err), 'deleting a row that is gone is a NotFoundError'
				assert destroy[Post](ctx, find_post(ctx, 'popular').id, find_post(ctx, 'draft').id, 999_999)! == 2
				assert query[Post]().count(ctx)! == 0
				continue
			}
			assert false, 'a deleted post was deleted again'
			continue
		}
		assert false, 'a deleted post was found'
	}
}

fn test_query_writes_set_updated_at() {
	for ctx in contexts() {
		before := db.truncate(time.utc(), 6)
		changed := query[Post]().where('slug', '=', 'draft').update(ctx, {
			'title': 'Still a draft'
		})!
		assert changed == 1
		draft := find_post(ctx, 'draft')
		updated := draft.updated_at or { time.Time{} }
		assert draft.title == 'Still a draft' && updated.unix_nano() >= before.unix_nano()
	}
}

fn test_create_many_creates_every_model_or_none() {
	for base in contexts() {
		heard := &Heard{}
		ctx := listening(base, heard)
		mut posts := [Post{
			title: 'One'
			slug:  'one'
		}, Post{
			title: 'Two'
			slug:  'two'
		}]
		create_many(ctx, mut posts)!
		assert posts[0].id != 0 && posts[1].id == posts[0].id + 1 && posts[1].status == 'draft'
		assert heard.lines == ['created One', 'created Two'], 'create_many heard ${heard.lines}'
		mut cleared := unsafe { heard }
		cleared.lines = []

		// The second repeats a slug, so neither is created.
		mut clashing := [Post{
			title: 'Three'
			slug:  'three'
		}, Post{
			title: 'Again'
			slug:  'one'
		}]
		create_many(ctx, mut clashing) or {
			assert db.is_unique_violation(err)
			assert clashing[0].id == 0, 'the list is left as it was'
			assert !query[Post]().where('slug', '=', 'three').exists(ctx)!
			assert heard.lines.len == 0, 'a failed create_many heard ${heard.lines}'
			continue
		}
		assert false, 'a repeated slug was created'
	}
}

fn test_find_many_and_keys() {
	for ctx in contexts() {
		all := query[Post]().order_by('id').get(ctx)!
		ids := keys(all)
		assert ids.len == 3
		found := query[Post]().order_by_desc('votes').find_many(ctx, [ids[0], ids[2], db.Value(999_999)])!
		assert found.map(it.title) == ['Draft', 'Hello']
		assert find_many[Post](ctx, []db.Value{})!.len == 0
	}
}

struct Follow {
pub mut:
	id          i64
	user_id     i64
	followed_id i64
	created_at  time.Time
}

fn (f Follow) table_name() string {
	return 'modeltest_follows'
}

struct Money {
	amount   i64
	currency string
}

struct Order {
pub mut:
	id       i64
	total    Money @[laravel.db.Embed]
	refunded Money @[laravel.db.Embed(prefix: 'refund')]
}

fn (o Order) table_name() string {
	return 'modeltest_orders'
}

fn test_replicate_copies_the_columns_into_a_new_model() {
	for ctx in contexts() {
		original := find_post(ctx, 'hello')
		mut copied := replicate(original)
		assert copied.id == 0 && db.is_zero(copied.created_at) && copied.updated_at == none
		assert copied.title == 'Hello' && copied.votes == 12
		copied.slug = 'hello-again'
		create(ctx, mut copied)!
		at := copied.published_at or { time.Time{} }
		assert copied.id != original.id && original.id != 0 && at.unix() == published.unix()
	}
}

fn test_embedded_values_span_several_columns() {
	for ctx in contexts() {
		db.exec(ctx, 'drop table if exists modeltest_orders')!
		db.exec(ctx, 'create table modeltest_orders (id integer primary key, total_amount integer not null, total_currency varchar(3) not null, refund_amount integer not null, refund_currency varchar(3) not null)')!
		mut order := Order{
			id:       1
			total:    Money{1500, 'USD'}
			refunded: Money{0, 'USD'}
		}
		create(ctx, mut order)!
		mut euros := Order{
			id:       2
			total:    Money{1500, 'EUR'}
			refunded: Money{0, 'USD'}
		}
		create(ctx, mut euros)!
		update(ctx, mut order, db.embed('refund', Money{500, 'USD'}))!
		assert order == Order{
			id:       1
			total:    Money{1500, 'USD'}
			refunded: Money{500, 'USD'}
		}
		found := query[Order]().where('total_amount', '=', 1500).where('total_currency', '=', 'USD').sole(ctx)!
		assert found == order
		query[Order]().where('id', '=', 2).update(ctx, db.embed('refund', Money{100, 'EUR'}))!
		rows := db.table('modeltest_orders').order_by('id').get[Order](ctx)!
		assert rows == [order, Order{
			id:       2
			total:    Money{1500, 'EUR'}
			refunded: Money{100, 'EUR'}
		}]
		db.exec(ctx, 'drop table modeltest_orders')!
	}
}

fn test_first_or_create_finds_or_creates() {
	for ctx in contexts() {
		existing, was_created := first_or_create[Post](ctx, {
			'slug': 'hello'
		}, {
			'title': 'Ignored'
		})!
		assert existing.title == 'Hello' && !was_created

		created, is_new := first_or_create[Post](ctx, {
			'slug': 'fresh'
		}, {
			'title': 'Fresh'
		})!
		assert is_new
		assert created.id != 0 && created.title == 'Fresh' && created.status == 'draft'
			&& !db.is_zero(created.created_at)
		row := find_post(ctx, 'fresh')
		assert row.id == created.id && row.created_at.unix_nano() == created.created_at.unix_nano()

		updated, again := update_or_create[Post](ctx, {
			'slug': 'fresh'
		}, {
			'title': 'Updated'
		})!
		assert !again && updated.id == created.id && updated.title == 'Updated'
		assert find_post(ctx, 'fresh').title == 'Updated'
	}
}

fn test_first_or_create_keeps_the_transaction_usable_after_a_unique_violation() {
	for ctx in contexts() {
		db.transaction(ctx, fn (tx context.Context) ! {
			// No post has this title, but the slug is taken.
			first_or_create[Post](tx, {
				'title': 'Other'
			}, {
				'slug': 'hello'
			}) or {
				assert db.is_unique_violation(err), err.msg()
				mut post := Post{
					title: 'After'
					slug:  'after'
				}
				create(tx, mut post)!
				return
			}
			return error('first_or_create created a post with a slug that is taken')
		})!
		assert find_post(ctx, 'after').title == 'After'
	}
}

fn test_first_or_create_in_a_transaction_returns_a_row_another_request_committed() {
	for ctx in contexts() {
		db.transaction(ctx, fn (tx context.Context) ! {
			// MySQL's plain reads in a transaction see the rows as of its
			// first read.
			query[Post]().count(tx)!
			mut theirs := Post{
				title: 'Theirs'
				slug:  'raced'
			}
			create(tx, mut theirs)!
			post, created := first_or_create[Post](tx, {
				'slug': 'raced'
			}, {
				'title': 'Mine'
			})!
			assert !created && post.id == theirs.id && post.title == 'Theirs'
		})!
	}
}

fn follows_table(ctx context.Context) ! {
	db.exec(ctx, 'drop table if exists modeltest_follows')!
	id := match db.dialect_of(ctx)! {
		.postgres { 'bigserial primary key' }
		.sqlite { 'integer primary key autoincrement' }
		else { 'bigint unsigned auto_increment primary key' }
	}
	stamp := if db.dialect_of(ctx)! == .postgres { 'timestamp(6)' } else { 'datetime(6)' }
	db.exec(ctx, 'create table modeltest_follows (id ${id}, user_id bigint not null, followed_id bigint not null, created_at ${stamp} null, unique (user_id, followed_id))')!
}

fn test_upsert_with_nothing_to_update_keeps_the_row() {
	for ctx in contexts() {
		follows_table(ctx)!
		for follow in [Follow{
			user_id:     1
			followed_id: 2
			created_at:  published
		}, Follow{
			user_id:     1
			followed_id: 2
		}] {
			upsert(ctx, [follow], ['user_id', 'followed_id'])!
		}
		follows := query[Follow]().get(ctx)!
		assert follows.len == 1 && follows[0].created_at.unix() == published.unix()
		db.exec(ctx, 'drop table modeltest_follows')!
	}
}

fn test_upsert_inserts_and_updates_by_unique_columns() {
	for ctx in contexts() {
		hello := find_post(ctx, 'hello')
		upsert(ctx, [Post{
			title: 'Hello again'
			slug:  'hello'
			votes: 1
		}, Post{
			title: 'Brand new'
			slug:  'brand-new'
			votes: 2
		}], ['slug'], 'title')!
		mut row := find_post(ctx, 'hello')
		assert row.id == hello.id && row.title == 'Hello again' && row.votes == 12
			&& row.created_at.unix_nano() == hello.created_at.unix_nano()
		inserted := find_post(ctx, 'brand-new')
		assert inserted.title == 'Brand new' && inserted.votes == 2 && inserted.status == 'draft'
			&& !db.is_zero(inserted.created_at)

		// Without update columns, every column but the id and created_at
		// is updated.
		upsert(ctx, [Post{
			title:      'Hello'
			slug:       'hello'
			votes:      3
			created_at: published
		}], ['slug'])!
		row = find_post(ctx, 'hello')
		assert row.id == hello.id && row.title == 'Hello' && row.votes == 3
			&& row.created_at.unix_nano() == hello.created_at.unix_nano()
	}
}

fn test_insert_many_inserts_in_batches_and_leaves_the_models_alone() {
	for ctx in contexts() {
		mut posts := []Post{}
		for i in 0 .. 250 {
			posts << Post{
				title: 'Bulk ${i}'
				slug:  'bulk-${i}'
				votes: i
			}
		}
		insert_many(ctx, posts)!
		assert posts[0].id == 0, 'insert_many leaves the models as they are'
		assert query[Post]().where_like('slug', 'bulk-%', true).count(ctx)! == 250
		last := find_post(ctx, 'bulk-249')
		assert last.votes == 249 && last.status == 'draft' && !db.is_zero(last.created_at)

		// One row that breaks the unique index leaves none of its batch.
		insert_many(ctx, [Post{
			title: 'More'
			slug:  'more'
		}, Post{
			title: 'Repeat'
			slug:  'bulk-1'
		}]) or {
			assert db.is_unique_violation(err)
			assert !query[Post]().where('slug', '=', 'more').exists(ctx)!
			continue
		}
		assert false, 'a repeated slug was inserted'
	}
}

struct Misspelled {
	id           i64
	title        string
	published_on ?time.Time
}

fn (m Misspelled) table_name() string {
	return 'modeltest_posts'
}

fn titles_of(q Builder[Post], ctx context.Context) []string {
	found := q.get(ctx) or { panic(err) }
	return found.map(it.title)
}

fn sorted(items []string) []string {
	mut out := items.clone()
	out.sort()
	return out
}

fn test_model_queries_have_the_query_builders_clauses() {
	for ctx in contexts() {
		db.table('modeltest_posts').where('title', '=', 'Popular').update(ctx, {
			'published_at': published.add_days(-365)
		})!
		posts := query[Post]()
		assert sorted(titles_of(posts.where_year('published_at', '=', 2026), ctx)) == ['Hello']
		assert sorted(titles_of(posts.where_month('published_at', '=', 11), ctx)) == [
			'Hello',
			'Popular',
		]
		assert sorted(titles_of(posts.where_day('published_at', '<>', 11), ctx)) == [
			'Hello',
			'Popular',
		]
		assert titles_of(posts.where_date('published_at', '<', '2026-01-01'), ctx) == ['Popular']
		assert sorted(titles_of(posts.where_time('published_at', '=', '12:00:00'), ctx)) == [
			'Hello',
			'Popular',
		]
		assert titles_of(posts.where('votes', '>', 400).union(posts.where('title', '=', 'Hello')).order_by('title'), ctx) == [
			'Draft',
			'Hello',
		]
		assert titles_of(posts.where('votes', '>', 400).union_all(posts.where('votes', '>', 400)), ctx) == [
			'Draft',
			'Draft',
		]
		assert titles_of(posts.order_by_desc('votes').limit(1).limit_per('status'), ctx) == ['Draft']
		assert titles_of(posts.join('modeltest_posts as others', 'others.votes', '>=', 'votes').distinct().order_by('title'), ctx) == [
			'Draft',
			'Hello',
			'Popular',
		]
		assert sorted(titles_of(posts.where_past('published_at'), ctx)) == ['Hello', 'Popular']
		assert sorted(titles_of(posts.where_like('title', '%o%', false), ctx)) == [
			'Hello',
			'Popular',
		]
		assert titles_of(posts.where_like('title', 'hel%', false).or_where_like('title', 'dra%', false).order_by('title'), ctx) == [
			'Draft',
			'Hello',
		]
		assert titles_of(posts.where_like('title', 'hel%', false).or_where_not_like('title', '%o%', false).order_by('title'), ctx) == [
			'Draft',
			'Hello',
		]
		assert titles_of(posts.order_by('votes').for_page(2, 1), ctx) == ['Popular']
		assert titles_of(posts.order_by('title').reorder().order_by_desc('votes').limit(1), ctx) == ['Draft']
		assert sorted(titles_of(posts.where_distinct_from('published_at', db.null), ctx)) == [
			'Hello',
			'Popular',
		]
		assert sorted(titles_of(posts.where_exists(db.table('modeltest_posts as others').where_column('others.votes', '>', 'modeltest_posts.votes')), ctx)) == [
			'Hello',
			'Popular',
		]
		assert titles_of(posts.in_order_of('title', ['Popular', 'Draft', 'Hello']), ctx) == [
			'Popular',
			'Draft',
			'Hello',
		]
		assert titles_of(posts.join('modeltest_posts as others', 'others.votes', '>=', 'votes').group_by([
			'id',
			'title',
			'slug',
			'body',
			'votes',
			'status',
			'published_at',
			'created_at',
			'updated_at',
		]).having_raw('count(*) >= ?', [2]).order_by('title'), ctx) == ['Hello', 'Popular']
	}
}

// A method of Builder can't take the type an aggregate returns, so these
// read through column, where the Go port has Sum, Avg and the others on
// the builder itself.
fn test_model_queries_aggregate_a_column() {
	for ctx in contexts() {
		posts := query[Post]()
		assert posts.column('votes').sum[i64](ctx)! == 611
		assert posts.where('votes', '>', 1000).column('votes').sum[i64](ctx)! == 0
		assert posts.scope(only_published).column('votes').avg[f64](ctx)! == 55.5
		assert posts.where('votes', '>', 1000).column('votes').avg[db.Value](ctx)! is db.Null
		assert posts.column('votes').min[i64](ctx)! == 12
		assert posts.scope(only_published).column('votes').max[i64](ctx)! == 99
		assert posts.column('published_at').max[time.Time](ctx)!.unix() == published.unix()
		assert posts.latest('votes').column('title').value[string](ctx)! == 'Draft'
		assert posts.order_by('id').column('votes').pluck[i64](ctx)!.len == posts.count(ctx)!
		assert posts.to_query().sum[i64](ctx, 'votes')! == 611
		posts.column('nope').sum[i64](ctx) or {
			assert err.msg().contains('has no column "nope"'), err.msg()
		}
		posts.where('votes', '>', 1000).column('title').value[string](ctx) or {
			assert db.is_not_found(err)
			assert posts.count_distinct(ctx, 'status')! == 1
			continue
		}
		assert false, 'the value of no post was found'
	}
}

fn test_model_query_clauses_check_and_qualify_their_columns() {
	search := db.FullText{
		columns: ['title', 'body']
		terms:   'laravel'
	}
	posts := query[Post]()
	wants := {
		'where_json_contains': [posts.where_json_contains('body->tags', 'go'),
			posts.where_json_doesnt_contain('body', 'go'),
			posts.where_full_text(search).order_by_relevance(search)]
	}
	for _, queries in wants {
		for q in queries {
			text, _ := q.to_sql(.postgres)!
			assert text.contains('"modeltest_posts"."body"') || text.contains('"modeltest_posts"."title"'), text
		}
	}
	mut text, _ := posts.where_json_length('body->tags', '>', 1).to_sql(.postgres)!
	assert text.contains('jsonb_array_length(("modeltest_posts"."body"::jsonb->\'tags\')) > $1'), text
	text, _ = posts.order_by('body->rank').to_sql(.postgres)!
	assert text.contains('order by ("modeltest_posts"."body"::jsonb->\'rank\') asc'), text
	text, _ = posts.order_by_vector_distance('body', [f32(1), 0]).to_sql(.postgres)!
	assert text.contains('"modeltest_posts"."body"'), text
	text, _ = posts.group_by(['id']).to_sql(.postgres)!
	assert text.contains('group by "modeltest_posts"."id"'), text

	want := 'model: Post has no column "titel": its columns are id, title, slug, body, votes, status, published_at, created_at, updated_at'
	for q in [
		posts.where_json_contains('titel->tags', 'go'),
		posts.where_full_text(db.FullText{ columns: ['titel'] }),
		posts.where_date('titel', '=', '2026-01-01'),
		posts.limit_per('titel'),
		posts.group_by(['id', 'titel']),
		posts.where_vector_similar_to('titel', [f32(1)], 0.5),
		posts.where('titel', '=', 'Hello'),
		posts.order_by('modeltest_posts.titel'),
		posts.where_group(fn (q Builder[Post]) Builder[Post] {
			return q.where_null('titel')
		}),
	] {
		q.to_sql(.postgres) or {
			assert err.msg() == want
			continue
		}
		assert false, 'a clause on a column the model lacks built a query'
	}

	// Another table's columns aren't the model's to check.
	joined, _ := posts.join('users', 'users.id', '=', 'votes').where('users.name', '=', 'Taylor').to_sql(.sqlite)!
	assert joined == 'select "modeltest_posts".* from "modeltest_posts" inner join "users" on "users"."id" = "modeltest_posts"."votes" where "users"."name" = ?'
}

// message returns the error of work that fails, and '' when it doesn't.
fn message(work fn () !) string {
	work() or { return err.msg() }
	return ''
}

fn test_unknown_columns_fail_with_the_models_columns() {
	for ctx in contexts() {
		want := 'model: Post has no column "titel": its columns are id, title, slug, body, votes, status, published_at, created_at, updated_at'
		assert message(fn [ctx] () ! {
			mut post := find_post(ctx, 'hello')
			update(ctx, mut post, {
				'titel': 'Hello'
			})!
		}) == want
		assert message(fn [ctx] () ! {
			upsert(ctx, []Post{}, ['titel'])!
		}) == want
		assert message(fn [ctx] () ! {
			query[Post]().where('titel', '=', 'Hello').get(ctx)!
		}) == want
		assert message(fn [ctx] () ! {
			query[Post]().where('titel', '=', 'Hello').update(ctx, {
				'title': 'x'
			})!
		}) == want
	}
}

fn test_a_field_without_a_column_is_an_error() {
	for ctx in contexts() {
		want := 'modeltest_posts has no column published_on for Misspelled.published_on'
		query[Misspelled]().order_by('id').get(ctx) or {
			assert err.msg().contains(want), err.msg()
			// A row that isn't there is no reason to miss the mistake.
			find[Misspelled](ctx, '999999') or {
				assert err.msg().contains(want), err.msg()
				continue
			}
			assert false, 'a find of a model with a field that has no column ran'
		}
		assert false, 'a model with a field that has no column was read'
	}
}

fn test_find_parses_the_key_to_the_id_fields_type() {
	for ctx in contexts() {
		popular := find_post(ctx, 'popular')
		assert find[Post](ctx, popular.id.str())!.title == 'Popular'
		assert find[Post](ctx, popular.id)!.title == 'Popular'
		// PostgreSQL refuses text that isn't a number for a bigint column,
		// so these would be server errors without parsing.
		for key in ['hello', '1.5', '99999999999999999999', '', '1000'] {
			find[Post](ctx, key) or {
				assert err is db.NotFoundError, 'find("${key}") returned ${err.msg()}'
				continue
			}
			assert false, 'find("${key}") found a post'
		}
	}
}

fn test_model_queries_read_backwards_and_by_cursor() {
	for ctx in contexts() {
		mut pages := [][]string{}
		mut chunks := query[Post]().chunk_by_id_desc(ctx, 2)
		for {
			page := chunks.next()!
			if page.len == 0 {
				break
			}
			pages << page.map(it.title)
		}
		assert pages == [['Draft', 'Popular'], ['Hello']]

		mut lazy := []string{}
		mut one := query[Post]().lazy_by_id_desc(ctx, 2)
		for one.next()! {
			lazy << one.row.title
		}
		assert lazy == ['Draft', 'Popular', 'Hello']

		mut read := []string{}
		mut cursor := query[Post]().order_by('votes').cursor(ctx)!
		for cursor.next()! {
			read << cursor.row.title
		}
		cursor.close()
		assert read == ['Hello', 'Popular', 'Draft']

		mut forward := []string{}
		mut by_page := query[Post]().chunk(ctx, 2)
		for {
			page := by_page.next()!
			if page.len == 0 {
				break
			}
			forward << page.map(it.title)
		}
		assert forward == ['Hello', 'Popular', 'Draft']
	}
}

fn test_select_of_a_union_is_a_subquery() {
	for ctx in contexts() {
		either := query[Post]().scope(only_published).where('votes', '<', 50).union(query[Post]().where('votes', '>', 400))
		posts := query[Post]().where_in_sub('id', either.select(['id'])).order_by('title').get(ctx)!
		assert posts.map(it.title) == ['Draft', 'Hello']
		slugs := db.table('modeltest_posts').where_not_in_sub('id', either.select(['id'])).pluck[string](ctx, 'slug')!
		assert slugs == ['popular']
	}
}

fn extreme(q Builder[Post]) Builder[Post] {
	return q.where('votes', '>', 400).or_where('votes', '<', 20)
}

fn test_a_scopes_conditions_stay_in_parentheses() {
	for ctx in contexts() {
		assert titles_of(query[Post]().scope(extreme).scope(only_published).order_by('title'), ctx) == ['Hello'], 'a condition after the scope'
		assert titles_of(query[Post]().where('votes', '>', 50).scope(extreme).order_by('title'), ctx) == ['Draft'], 'a condition before the scope'
		assert titles_of(query[Post]().where('votes', '>', 400).or_where('votes', '<', 20).scope(only_published).order_by('title'), ctx) == ['Hello'], 'an or before the scope'
	}
}

fn test_model_where_comparison_shorthands() {
	for ctx in contexts() {
		posts := query[Post]()
		assert titles_of(posts.where_eq('votes', 12).order_by('votes'), ctx) == ['Hello']
		assert titles_of(posts.where_ne('votes', 12).order_by('votes'), ctx) == [
			'Popular',
			'Draft',
		]
		assert titles_of(posts.where_gt('votes', 99).order_by('votes'), ctx) == ['Draft']
		assert titles_of(posts.where_ge('votes', 99).order_by('votes'), ctx) == [
			'Popular',
			'Draft',
		]
		assert titles_of(posts.where_lt('votes', 99).order_by('votes'), ctx) == ['Hello']
		assert titles_of(posts.where_le('votes', 99).order_by('votes'), ctx) == [
			'Hello',
			'Popular',
		]
		assert titles_of(posts.where_eq('votes', 12).or_where_eq('votes', 500).order_by('votes'), ctx) == [
			'Hello',
			'Draft',
		]
		assert titles_of(posts.where_lt('votes', 20).or_where_gt('votes', 200).order_by('votes'), ctx) == [
			'Hello',
			'Draft',
		]
	}
}

// Story is a post with hooks: its slug follows its title, a locked one
// can't change or be deleted, and each create records a ticket in the
// same transaction.
struct Story {
mut:
	id         i64
	title      string
	slug       string
	status     string @[laravel.db.Default]
	created_at time.Time
	updated_at ?time.Time
}

fn (s Story) table_name() string {
	return 'modeltest_posts'
}

fn (mut s Story) creating(ctx context.Context) ! {
	if s.title == '' {
		return error('a story needs a title')
	}
	s.slug = s.title.to_lower().replace(' ', '-')
	db.table('modeltest_tickets').insert(ctx, {
		'priority': db.Value(s.title.len)
	})!
}

fn (s Story) updating(_ context.Context, mut values db.Values) ! {
	if s.status == 'locked' {
		return error('the story is locked')
	}
	if title := values['title'] {
		values['slug'] = title.string_or('').to_lower().replace(' ', '-')
	}
}

fn (s Story) deleting(_ context.Context) ! {
	if s.status == 'locked' {
		return error('the story is locked')
	}
}

// Almost has a method with a hook's name and other parameters, which is
// not a hook.
struct Almost {
	id i64
}

fn (a Almost) creating() ! {
}

fn test_hooks_of_lists_a_models_hooks() {
	assert hooks_of[Story]() == ['creating', 'updating', 'deleting']
	assert hooks_of[Post]() == []
	assert hooks_of[Almost]() == []
	assert table_of[Story]() == 'modeltest_posts'
	assert table_of[Almost]() == 'almosts'
}

fn ticket_count(ctx context.Context) int {
	return int(db.table('modeltest_tickets').count(ctx) or { panic(err) })
}

fn test_hooks_run_in_the_writes_transaction() {
	for ctx in contexts() {
		mut story := Story{
			title: 'Laravel for V'
		}
		create(ctx, mut story)!
		assert story.slug == 'laravel-for-v'
		assert find_post(ctx, 'laravel-for-v').id == story.id
		assert ticket_count(ctx) == 1

		// The slug is taken, so the insert fails, and the hook's ticket
		// rolls back with it. A hook's own error stops the insert.
		mut second := Story{
			title: 'Laravel for V'
		}
		create(ctx, mut second) or { assert db.is_unique_violation(err), err.msg() }
		assert second.id == 0 && second.slug == 'laravel-for-v'
		assert ticket_count(ctx) == 1
		mut untitled := Story{}
		assert message(fn [ctx, mut untitled] () ! {
			create(ctx, mut untitled)!
		}) == 'a story needs a title'

		// update and save write the slug the hook adds.
		update(ctx, mut story, {
			'title': 'Hooks in V'
		})!
		assert story.slug == 'hooks-in-v'
		story.title = 'Saved Hooks'
		save(ctx, mut story)!
		assert find_post(ctx, 'saved-hooks').title == 'Saved Hooks'
		assert story.slug == 'saved-hooks'

		// first_or_create runs creating on the row it inserts, and
		// update_or_create runs updating on the row it finds.
		made, was_made := first_or_create[Story](ctx, {
			'title': 'Found Or Made'
		}, db.Values(map[string]db.Value{}))!
		assert was_made && made.slug == 'found-or-made' && made.id > 0
		assert ticket_count(ctx) == 2
		remade, was_remade := update_or_create[Story](ctx, {
			'slug': 'found-or-made'
		}, {
			'title': 'Remade'
		})!
		assert !was_remade && remade.slug == 'remade' && remade.id == made.id
		assert ticket_count(ctx) == 2

		// A locked story can't change or be deleted.
		update(ctx, mut story, {
			'status': 'locked'
		})!
		assert message(fn [ctx, story] () ! {
			mut locked := story
			update(ctx, mut locked, {
				'title': 'Changed'
			})!
		}) == 'the story is locked'
		assert find_post(ctx, 'saved-hooks').title == 'Saved Hooks'
		assert message(fn [ctx, story] () ! {
			delete(ctx, story)!
		}) == 'the story is locked'
		assert message(fn [ctx, story] () ! {
			destroy[Story](ctx, story.id)!
		}) == 'the story is locked'
		assert query[Story]().where('id', '=', story.id).exists(ctx)!
		story.status = 'draft'
		delete(ctx, story)!
		assert !query[Story]().where('id', '=', story.id).exists(ctx)!
	}
}

struct UuidInvoice {
mut:
	id     string @[laravel.db.Uuid]
	number string
}

fn (i UuidInvoice) table_name() string {
	return 'modeltest_uuid_invoices'
}

struct UlidOrder {
mut:
	id     string @[laravel.db.Ulid]
	number string
}

fn (o UlidOrder) table_name() string {
	return 'modeltest_ulid_orders'
}

struct NumberMarked {
	id i64 @[laravel.db.Uuid]
}

// version returns the version digit of a UUID, or 0 for text that isn't
// one.
fn version(id string) u8 {
	if id.len != 36 || id[8] != `-` || id[13] != `-` || id[18] != `-` || id[23] != `-` {
		return 0
	}
	return id[14]
}

// The Go port also fills a uuid.UUID field without a mark. A model here
// holds its key as a string, marked with what makes it.
fn test_auto_generated_uuid_and_ulid_primary_keys() {
	for ctx in contexts() {
		schema.drop_if_exists(ctx, 'modeltest_uuid_invoices')!
		schema.create(ctx, 'modeltest_uuid_invoices', fn (mut table schema.Blueprint) {
			table.uuid('id').primary()
			table.string('number')
		})!
		schema.drop_if_exists(ctx, 'modeltest_ulid_orders')!
		schema.create(ctx, 'modeltest_ulid_orders', fn (mut table schema.Blueprint) {
			table.ulid('id').primary()
			table.string('number')
		})!

		// A marked id gets a version 7 UUID on create.
		mut first := UuidInvoice{
			number: 'INV-1'
		}
		create(ctx, mut first)!
		assert version(first.id) == `7`, first.id
		assert find[UuidInvoice](ctx, first.id)!.number == 'INV-1'

		// An id the caller set is kept.
		explicit := '019a6c1e-7b2d-7c3e-8f4a-5b6c7d8e9f01'
		mut kept := UuidInvoice{
			id:     explicit
			number: 'INV-2'
		}
		create(ctx, mut kept)!
		assert kept.id == explicit

		// first_or_create and insert_many make keys too.
		found, created := first_or_create[UuidInvoice](ctx, {
			'number': 'INV-3'
		}, db.Values(map[string]db.Value{}))!
		assert created && version(found.id) == `7`, found.id
		insert_many(ctx, [UuidInvoice{
			number: 'INV-4'
		}, UuidInvoice{
			number: 'INV-5'
		}])!
		invoices := query[UuidInvoice]().order_by('number').get(ctx)!
		assert invoices.map(it.number) == ['INV-1', 'INV-2', 'INV-3', 'INV-4', 'INV-5']
		assert invoices.all(version(it.id) == `7`)
		mut ids := invoices.map(it.id)
		ids.sort()
		assert ids.len == 5 && ids[0] != ids[1] && ids[3] != ids[4]

		// An id marked Ulid gets 26 characters.
		mut order := UlidOrder{
			number: 'ORD-1'
		}
		create(ctx, mut order)!
		assert order.id.len == 26, order.id
		loaded := find[UlidOrder](ctx, order.id)!
		assert loaded.id == order.id && loaded.number == 'ORD-1'
		upsert(ctx, [UlidOrder{
			number: 'ORD-2'
		}], ['id'])!
		assert query[UlidOrder]().count(ctx)! == 2

		schema.drop_if_exists(ctx, 'modeltest_uuid_invoices')!
		schema.drop_if_exists(ctx, 'modeltest_ulid_orders')!
	}
	assert message(fn () ! {
		key_generator[NumberMarked]()!
	}) == 'model: NumberMarked.id is marked @[laravel.db.Uuid], which makes text, so its type must be string'
	assert key_generator[Post]()! == ''
}

fn test_find_many_returns_the_models_with_the_keys() {
	for ctx in contexts() {
		hello := find_post(ctx, 'hello')
		draft := find_post(ctx, 'draft')
		posts := query[Post]().order_by('title').find_many(ctx, [db.Value(draft.id), hello.id, i64(9999)])!
		assert posts.map(it.title) == ['Draft', 'Hello']
		assert find_many[Post](ctx, []db.Value{})!.len == 0
	}
}

struct Settings {
	theme         string
	notifications bool
}

struct Member {
mut:
	id          i64
	name        string
	preferences Settings @[laravel.db.JsonColumn]
	updated_at  ?time.Time
}

fn (m Member) table_name() string {
	return 'modeltest_members'
}

fn test_update_writes_one_key_of_a_json_column() {
	for ctx in contexts() {
		schema.drop_if_exists(ctx, 'modeltest_members')!
		schema.create(ctx, 'modeltest_members', fn (mut table schema.Blueprint) {
			table.id()
			table.string('name')
			table.json('preferences')
			table.timestamp('updated_at').nullable()
		})!
		mut taylor := Member{
			name:        'Taylor'
			preferences: Settings{
				theme:         'light'
				notifications: true
			}
		}
		mut other := Member{
			name:        'Abigail'
			preferences: Settings{
				theme:         'light'
				notifications: true
			}
		}
		create(ctx, mut taylor)!
		create(ctx, mut other)!

		update(ctx, mut taylor, {
			'preferences->theme': db.Value('dark')
			'name':               'Taylor Otwell'
		})!
		want := Settings{
			theme:         'dark'
			notifications: true
		}
		assert taylor.preferences == want && taylor.name == 'Taylor Otwell' && taylor.updated_at != none
		assert fresh(ctx, taylor)!.preferences == want
		assert fresh(ctx, other)!.preferences.theme == 'light'

		// A query writes the key on every matching row.
		query[Member]().update(ctx, {
			'preferences->notifications': db.Value(false)
		})!
		assert fresh(ctx, other)!.preferences == Settings{
			theme: 'light'
		}
		assert message(fn [ctx, taylor] () ! {
			mut changed := taylor
			update(ctx, mut changed, {
				'prefs->theme': db.Value('dark')
			})!
		}) == 'model: Member has no column "prefs": its columns are id, name, preferences, updated_at'
	}
}

// These are the Go port's lifecycle_test.go tests of single models. Its
// destroy test also checks the Deleted events, which wait for the event
// package.

fn test_fresh_reads_the_row_into_a_new_model() {
	for ctx in contexts() {
		mut hello := find_post(ctx, 'hello')
		query[Post]().where('slug', '=', 'hello').update(ctx, {
			'title': db.Value('Changed')
		})!
		renewed := fresh(ctx, hello)!
		assert renewed.title == 'Changed' && hello.title == 'Hello'
		delete(ctx, hello)!
		fresh(ctx, hello) or {
			assert db.is_not_found(err)
			continue
		}
		assert false, 'fresh found a deleted post'
	}
}

fn test_destroy_deletes_each_model_with_its_hooks() {
	for base in contexts() {
		heard := &Heard{}
		ctx := listening(base, heard)
		hello := find_post(ctx, 'hello')
		draft := find_post(ctx, 'draft')
		assert destroy[Post](ctx, hello.id, draft.id, i64(9999))! == 2
		left := query[Post]().to_query().pluck[string](ctx, 'slug')!
		assert left == ['popular']
		assert heard.lines == ['deleted Hello', 'deleted Draft'], 'destroy heard ${heard.lines}'

		// A deleting hook that refuses rolls back every delete.
		mut locked := Story{
			title:  'Locked'
			status: 'locked'
		}
		mut other := Story{
			title: 'Other'
		}
		create(event.muted(ctx), mut locked)!
		create(event.muted(ctx), mut other)!
		assert message(fn [ctx, other, locked] () ! {
			destroy[Story](ctx, other.id, locked.id)!
		}) == 'the story is locked'
		assert query[Story]().where_in('id', [db.Value(other.id), locked.id]).count(ctx)! == 2
	}
}

fn test_keys_returns_the_models_ids_in_order() {
	posts := [Post{
		id: 3
	}, Post{
		id: 1
	}, Post{
		id: 2
	}]
	assert keys(posts) == [db.Value(i64(3)), i64(1), i64(2)]
}

// These are the Go port's paginate_test.go tests.

fn test_model_queries_paginate() {
	for ctx in contexts() {
		popular := query[Post]().scope(only_published).order_by_desc('votes')
		second := popular.paginate(ctx, pagination.Page{
			number: 2
			size:   1
		})!
		assert second.items().map(it.title) == ['Hello'] && second.total() == 2
		first := popular.simple_paginate(ctx, pagination.Page{
			size: 1
		})!
		assert first.items().map(it.title) == ['Popular'] && first.has_more_pages()
	}
}

fn test_model_queries_cursor_paginate_by_qualified_columns() {
	for ctx in contexts() {
		// create stamps every post in the same second, so the id decides.
		newest := query[Post]().latest('created_at').latest('id')
		first := newest.cursor_paginate(ctx, pagination.Page{
			size: 2
		})!
		next := pagination.parse_cursor(first.next_cursor().str())!
		assert 'modeltest_posts.created_at' in next.values, '${next.values}'

		second := newest.cursor_paginate(ctx, pagination.Page{
			size:   2
			cursor: next
		})!
		assert [first.items().map(it.title), second.items().map(it.title)] == [
			['Draft', 'Popular'],
			['Hello'],
		]
		back := newest.cursor_paginate(ctx, pagination.Page{
			size:   2
			cursor: second.previous_cursor()
		})!
		assert back.items().map(it.title) == ['Draft', 'Popular'] && back.on_first_page()

		// A model query without an order pages by id.
		by_id := query[Post]().cursor_paginate(ctx, pagination.Page{
			size: 2
		})!
		assert by_id.items().map(it.title) == ['Hello', 'Popular']
	}
}

// replica_url names another database on the server of a URL.
fn replica_url(url string, database string) string {
	return url.all_before_last('/') + '/' + database
}

fn test_writes_read_their_rows_back_from_the_writer() {
	for variable in ['LARAVEL_TEST_MYSQL_URL', 'LARAVEL_TEST_MARIADB_URL'] {
		url := os.getenv(variable)
		if url == '' {
			continue
		}
		// The database returns no written rows, so a write reads them back,
		// from the writer and not from the empty replica.
		mut ctx := context.Context(context.background())
		for one in contexts() {
			if db.dialect_of(one)! in [.mysql, .mariadb] && db.dialect_of(one)!.str() == url.all_before(':') {
				ctx = one
			}
		}
		db.exec(ctx, 'create database if not exists modeltest_replica')!
		for table in ['modeltest_posts', 'modeltest_tickets'] {
			db.exec(ctx, 'drop table if exists modeltest_replica.${table}')!
			db.exec(ctx, 'create table modeltest_replica.${table} like ${table}')!
		}
		database := db.open(
			drivers:     [mysql.driver]
			connections: {
				'default': db.Connection{
					url:        url
					read_hosts: [replica_url(url, 'modeltest_replica')]
				}
			}
		)!
		mut bg := context.background()
		replicated := db.with_database(bg, database)

		mut post := Post{
			title: 'Fresh'
			slug:  'fresh'
		}
		create(replicated, mut post)!
		assert post.id != 0 && post.status == 'draft'
		update(replicated, mut post, {
			'title': db.Value('Edited')
		})!
		assert post.title == 'Edited'
		increment(replicated, mut post, 'votes', 3)!
		assert post.votes == 3
		post.status = 'published'
		save(replicated, mut post)!
		assert post.status == 'published' && post.updated_at != none

		mut ticket := Ticket{}
		create(replicated, mut ticket)!
		assert ticket.id != 0 && ticket.priority == 3
	}
}

fn test_first_or_create_and_update_or_create_read_from_the_writer() {
	dir := os.join_path(os.temp_dir(), 'laravel_model_replicas_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	writer_url := 'sqlite://${dir}/writer.sqlite'
	replica_url_ := 'sqlite://${dir}/replica.sqlite'
	open_one := fn (url string, read_hosts []string) !context.Context {
		database := db.open(
			drivers:     [sqlite.driver]
			connections: {
				'default': db.Connection{
					url:        url
					read_hosts: read_hosts
				}
			}
		)!
		mut bg := context.background()
		return db.with_database(bg, database)
	}
	writer := open_one(writer_url, [])!
	replica := open_one(replica_url_, [])!
	table := "create table modeltest_posts (id integer primary key autoincrement, title varchar(255) not null, slug varchar(255) not null unique, body text null, votes integer not null default 0, status varchar(20) not null default 'draft', published_at datetime null, created_at datetime null, updated_at datetime null)"
	db.exec(writer, table)!
	db.exec(replica, table)!

	// A row on both, with stale values on the replica.
	mut primary := Post{
		title:  'Primary'
		slug:   'stale'
		status: 'published'
	}
	create(writer, mut primary)!
	mut stale := Post{
		title:  'Replica'
		slug:   'stale'
		status: 'draft'
	}
	create(replica, mut stale)!
	// Rows only on the writer, as replication lag leaves them.
	mut writer_only := Post{
		title:  'WriterOnly'
		slug:   'writer-only'
		status: 'draft'
	}
	create(writer, mut writer_only)!
	mut update_only := Post{
		title:  'UpdateOnly'
		slug:   'update-only'
		status: 'draft'
	}
	create(writer, mut update_only)!

	replicated := open_one(writer_url, [replica_url_])!
	fresh_request := fn [replicated] () context.Context {
		return db.track_writes(replicated)
	}

	// An ordinary read goes to the replica before any write.
	assert query[Post]().where('slug', '=', 'stale').first(fresh_request())!.title == 'Replica'

	// first_or_create reads the writer's row, not the replica's stale copy.
	mut found, mut created := first_or_create[Post](fresh_request(), {
		'slug': db.Value('stale')
	}, {
		'title': db.Value('Ignored')
	})!
	assert !created && found.title == 'Primary' && found.status == 'published'

	// It finds a row only the writer has, on a column that isn't unique,
	// without inserting another.
	found, created = first_or_create[Post](fresh_request(), {
		'title': db.Value('WriterOnly')
	}, {
		'slug': db.Value('duplicate')
	})!
	assert !created && found.slug == 'writer-only'
	assert query[Post]().where('title', '=', 'WriterOnly').count(writer)! == 1

	// update_or_create reads the writer's row, so the update's check of
	// what changed doesn't skip setting a column back to the value the
	// lagging replica still holds.
	found, created = update_or_create[Post](fresh_request(), {
		'slug': db.Value('stale')
	}, {
		'status': db.Value('draft')
	})!
	assert !created && found.title == 'Primary' && found.status == 'draft'
	assert find_post(writer, 'stale').status == 'draft'

	found, created = update_or_create[Post](fresh_request(), {
		'title': db.Value('UpdateOnly')
	}, {
		'slug':   db.Value('update-only-new')
		'status': 'published'
	})!
	assert !created && found.slug == 'update-only-new' && found.status == 'published'
	assert query[Post]().where('title', '=', 'UpdateOnly').count(writer)! == 1

	// In a transaction on a replicated connection, both stay on the
	// transaction and roll back with it.
	db.transaction(fresh_request(), fn (tx context.Context) ! {
		mut in_tx := Post{
			title:  'InTx'
			slug:   'in-tx'
			status: 'published'
		}
		create(tx, mut in_tx)!
		got, was_created := first_or_create[Post](tx, {
			'slug': db.Value('in-tx')
		}, {
			'title': db.Value('Ignored')
		})!
		assert !was_created && got.id == in_tx.id && got.title == 'InTx'
		changed, changed_created := update_or_create[Post](tx, {
			'slug': db.Value('in-tx')
		}, {
			'status': db.Value('draft')
		})!
		assert !changed_created && changed.status == 'draft'
		_, made := first_or_create[Post](tx, {
			'slug': db.Value('tx-created')
		}, {
			'title': db.Value('TxCreated')
		})!
		assert made
		return error('rollback')
	}) or { assert err.msg() == 'rollback' }
	for slug in ['in-tx', 'tx-created'] {
		assert !query[Post]().where('slug', '=', slug).exists(writer)!
	}
}

// These are the Go port's route_test.go tests. FakeRequest is a route's
// request with its parameters, as web.Request is.
struct FakeRequest {
	ctx    context.Context
	params map[string]string
	fields map[string]string
}

fn (r &FakeRequest) deadline() ?time.Time {
	return r.ctx.deadline()
}

fn (r &FakeRequest) value(key context.Key) ?context.Any {
	return r.ctx.value(key)
}

fn (mut r FakeRequest) done() chan int {
	mut c := r.ctx
	return c.done()
}

fn (mut r FakeRequest) err() IError {
	mut c := r.ctx
	return c.err()
}

fn (r &FakeRequest) path_value(name string) string {
	return r.params[name] or { '' }
}

fn (r &FakeRequest) route_field(param string) string {
	return r.fields[param] or { '' }
}

fn request_of(ctx context.Context, params map[string]string) &FakeRequest {
	return &FakeRequest{
		ctx:    ctx
		params: params
	}
}

// SluggedPost is a post whose route key is its slug.
struct SluggedPost {
	id    i64
	title string
	slug  string
	votes i64
}

fn (s SluggedPost) table_name() string {
	return 'modeltest_posts'
}

fn (s SluggedPost) route_key_name() string {
	return 'slug'
}

fn not_found(work fn () !) bool {
	work() or { return db.is_not_found(err) }
	return false
}

fn test_from_route_finds_the_model_by_its_route_key() {
	for ctx in contexts() {
		hello := find_post(ctx, 'hello')
		by_id := from_route[Post](request_of(ctx, {
			'post': hello.id.str()
		}), 'post')!
		assert by_id.id == hello.id
		by_slug := from_route[SluggedPost](request_of(ctx, {
			'post': 'hello'
		}), 'post')!
		assert by_slug.id == hello.id
		// A slugged post's route key is its slug, so its id doesn't find it.
		assert not_found(fn [ctx, hello] () ! {
			from_route[SluggedPost](request_of(ctx, {
				'post': hello.id.str()
			}), 'post')!
		})
		// from_route_by picks another column for one route, and reads the
		// parameter as the column's type.
		by_votes := from_route_by[Post](request_of(ctx, {
			'votes': '99'
		}), 'votes', 'votes')!
		assert by_votes.title == 'Popular'
		assert not_found(fn [ctx] () ! {
			from_route_by[Post](request_of(ctx, {
				'votes': 'many'
			}), 'votes', 'votes')!
		})
		// A route that names its column, as {post:slug} does.
		slugged := &FakeRequest{
			ctx:    ctx
			params: {
				'post': 'popular'
			}
			fields: {
				'post': 'slug'
			}
		}
		assert from_route[Post](slugged, 'post')!.title == 'Popular'
		// A query's clauses apply, so a public route finds only published
		// posts.
		assert not_found(fn [ctx] () ! {
			query[Post]().scope(only_published).from_route_by(request_of(ctx, {
				'post': 'draft'
			}), 'post', 'slug')!
		})
	}
}

struct OptionalRoutePost {
	id    i64
	code  ?string
	votes ?i64
}

fn (o OptionalRoutePost) table_name() string {
	return 'modeltest_pointer_route_posts'
}

fn test_from_route_by_reads_optional_columns() {
	for ctx in contexts() {
		schema.drop_if_exists(ctx, 'modeltest_pointer_route_posts')!
		schema.create(ctx, 'modeltest_pointer_route_posts', fn (mut table schema.Blueprint) {
			table.id()
			table.string('code').nullable()
			table.big_integer('votes').nullable()
		})!
		mut post := OptionalRoutePost{
			code:  'SAVE'
			votes: 42
		}
		create(ctx, mut post)!
		by_code := from_route_by[OptionalRoutePost](request_of(ctx, {
			'code': 'SAVE'
		}), 'code', 'code')!
		assert by_code.id == post.id
		by_votes := from_route_by[OptionalRoutePost](request_of(ctx, {
			'votes': '42'
		}), 'votes', 'votes')!
		assert by_votes.id == post.id
		assert not_found(fn [ctx] () ! {
			from_route_by[OptionalRoutePost](request_of(ctx, {
				'votes': 'many'
			}), 'votes', 'votes')!
		})
	}
}

struct MisroutedPost {
	id    i64
	title string
}

fn (m MisroutedPost) table_name() string {
	return 'modeltest_posts'
}

fn (m MisroutedPost) route_key_name() string {
	return 'permalink'
}

fn test_a_route_key_name_that_is_no_column_is_an_error() {
	ctx := contexts()[0]
	assert message(fn [ctx] () ! {
		query[MisroutedPost]().get(ctx)!
	}) == 'model: MisroutedPost\'s route_key_name names "permalink", which isn\'t one of its columns'
}

fn test_route_key_is_what_a_link_to_the_model_holds() {
	post := SluggedPost{
		id:   3
		slug: 'hello'
	}
	assert route_key(Post{ id: 3 }, '')! == db.Value(i64(3))
	assert route_key(post, '')! == db.Value('hello')
	assert route_key(post, 'id')! == db.Value(i64(3))
	assert message(fn [post] () ! {
		route_key(post, 'permalink')!
	}) == 'model: SluggedPost has no permalink column'
}

// A web.Request is a RouteRequest.
fn test_a_web_request_finds_a_model() {
	for ctx in contexts() {
		hello := find_post(ctx, 'hello')
		mut r := &web.Request{
			ctx: ctx
		}
		r.set_path_value('post', hello.id.str())
		assert from_route[Post](r, 'post')!.title == 'Hello'
		r.set_route(web.Route{
			fields: {
				'post': 'slug'
			}
		})
		r.set_path_value('post', 'draft')
		assert from_route[Post](r, 'post')!.title == 'Draft'
	}
}

// These are the Go port's model/rule_test.go tests. Go's subtest of a
// custom id column isn't ported: a V model's key is its id column. Go's
// panics are checked through the errors that the panics carry, since V
// can't recover from one.

struct NestedSlugEntry {
pub mut:
	slug string
}

fn (e &NestedSlugEntry) rules() validation.Rules {
	return validation.rules_for(e, rule.field(&e.slug, unique[Post]()))
}

struct NestedSlugBatch {
pub mut:
	items []NestedSlugEntry
}

struct SlugPostForm {
pub mut:
	slug    string
	post_id i64
}

struct NamedSlugForm {
pub mut:
	url_slug    string
	parent_slug string
}

struct SlugForm {
pub mut:
	slug string
}

fn test_model_unique_and_exists_rules() {
	for ctx in contexts() {
		hello := query[Post]().where_eq('slug', 'hello').first(ctx)!
		popular := query[Post]().where_eq('slug', 'popular').first(ctx)!
		draft := query[Post]().where_eq('slug', 'draft').first(ctx)!

		// default columns infer the field's name for unique, and id for exists
		mut f := SlugPostForm{
			slug:    'hello'
			post_id: 9999
		}
		mut errs := validation.validate(ctx, &f, rule.field(&f.slug, rule.required, unique[Post]()),
			rule.field(&f.post_id, rule.required, exists[Post]()))!
		assert errs.messages('slug') == ['The slug has already been taken.']
		assert errs.messages('post_id') == ['The selected post id is invalid.']
		f.slug, f.post_id = 'brand-new', hello.id
		errs = validation.validate(ctx, &f, rule.field(&f.slug, rule.required, unique[Post]()),
			rule.field(&f.post_id, rule.required, exists[Post]()))!
		assert errs.len == 0, 'unexpected errors: ${errs}'

		// explicit column names and custom messages
		mut named := NamedSlugForm{
			url_slug:    'hello'
			parent_slug: 'missing'
		}
		errs = validation.validate(ctx, &named, rule.field(&named.url_slug, unique_on[Post]('slug').message('That slug is taken.')),
			rule.field(&named.parent_slug, exists_on[Post]('slug').message('Pick an existing post.')))!
		assert errs.messages('url_slug') == ['That slug is taken.']
		assert errs.messages('parent_slug') == ['Pick an existing post.']
		named.url_slug, named.parent_slug = 'fresh', 'popular'
		errs = validation.validate(ctx, &named, rule.field(&named.url_slug, unique_on[Post]('slug').message('That slug is taken.')),
			rule.field(&named.parent_slug, exists_on[Post]('slug').message('Pick an existing post.')))!
		assert errs.len == 0, 'unexpected errors: ${errs}'

		// a nested struct's field infers the column from the last part of its path
		batch := NestedSlugBatch{
			items: [NestedSlugEntry{
				slug: 'hello'
			}, NestedSlugEntry{
				slug: 'fresh'
			}]
		}
		errs = validation.validate(ctx, &batch)!
		assert errs.messages('items.0.slug') == ['The items.0.slug has already been taken.']
		assert errs.messages('items.1.slug').len == 0

		// ignore takes the model, and ignore_key its id or db.null
		check := fn [ctx] (name string, r UniqueRule[Post], slug string, want_pass bool) ! {
			form := SlugForm{
				slug: slug
			}
			found := validation.validate(ctx, &form, rule.field(&form.slug, r))!
			assert (found.len == 0) == want_pass, '${name}: ${found}'
		}
		check('model same row', unique[Post]().ignore(hello), 'hello', true)!
		check('model other row', unique[Post]().ignore(hello), 'popular', false)!
		check('id same row', unique[Post]().ignore_key(hello.id), 'hello', true)!
		check('id other row', unique[Post]().ignore_key(hello.id), 'popular', false)!
		check('null', unique[Post]().ignore_key(db.null), 'hello', false)!

		// where with db.null matches NULL rather than skipping the check
		mut g := SlugPostForm{
			slug: 'hello'
		}
		errs = validation.validate(ctx, &g, rule.field(&g.slug, rule.unique('modeltest_posts',
			'slug').ignore(db.null)))!
		assert errs.messages('slug').len == 1, 'rule.unique.ignore(db.null) skipped the check: ${errs}'
		g.slug = 'draft'
		errs = validation.validate(ctx, &g, rule.field(&g.slug, rule.unique('modeltest_posts',
			'slug').where('published_at', db.null)))!
		assert errs.messages('slug').len == 1, 'rule.unique.where(db.null) skipped the check: ${errs}'
		errs = validation.validate(ctx, &g, rule.field(&g.slug, unique[Post]().where('published_at',
			db.null)))!
		assert errs.messages('slug').len == 1, 'model.unique.where(db.null) skipped the check: ${errs}'
		g.post_id = draft.id
		errs = validation.validate(ctx, &g, rule.field(&g.post_id, rule.exists('modeltest_posts',
			'id').where('published_at', db.null)))!
		assert errs.len == 0, 'rule.exists.where(db.null) failed for a NULL row: ${errs}'
		errs = validation.validate(ctx, &g, rule.field(&g.post_id, exists[Post]().where('published_at',
			db.null)))!
		assert errs.len == 0, 'model.exists.where(db.null) failed for a NULL row: ${errs}'
		g.post_id = popular.id
		errs = validation.validate(ctx, &g, rule.field(&g.post_id, exists[Post]().where('published_at',
			db.null)))!
		assert errs.messages('post_id').len == 1, 'model.exists.where(db.null) passed a row that isn\'t NULL: ${errs}'

		// where and where_group scope the query with a model builder
		base_unique := unique[Post]()
		base_exists := exists[Post]()
		scoped_unique := base_unique.where_group(fn (q Builder[Post]) Builder[Post] {
			return q.where_eq('votes', 99).or_where_eq('votes', 500)
		})
		scoped_exists := base_exists.where('published_at', db.null)
		mut s := SlugPostForm{
			slug:    'hello'
			post_id: draft.id
		}
		errs = validation.validate(ctx, &s, rule.field(&s.slug, scoped_unique), rule.field(&s.post_id,
			scoped_exists))!
		assert errs.len == 0, 'unexpected errors: ${errs}'
		s.slug, s.post_id = 'popular', popular.id
		errs = validation.validate(ctx, &s, rule.field(&s.slug, scoped_unique), rule.field(&s.post_id,
			scoped_exists))!
		assert errs.messages('slug').len == 1 && errs.messages('post_id').len == 1, 'expected both fields to fail, got ${errs}'
		// the base rules weren't changed by the calls on them
		s.slug, s.post_id = 'hello', popular.id
		errs = validation.validate(ctx, &s, rule.field(&s.slug, base_unique), rule.field(&s.post_id,
			base_exists))!
		assert errs.messages('slug').len == 1 && errs.messages('post_id').len == 0, 'the base rules changed: ${errs}'

		// a list or an object fails without a query
		if _ := unique_on[Post]('slug').validate(ctx, validation.Field{
			path:    'slug'
			value:   [validation.Value('a')]
			present: true
		})
		{
			assert false, 'unique passed a list'
		} else {
			assert err is validation.Failure && (err as validation.Failure).rule == 'unique', err.msg()
		}
		if _ := exists[Post]().validate(ctx, validation.Field{
			path:    'post_id'
			value:   {
				'id': validation.Value(i64(1))
			}
			present: true
		})
		{
			assert false, 'exists passed an object'
		} else {
			assert err is validation.Failure && (err as validation.Failure).rule == 'exists', err.msg()
		}
	}
}

struct NoIdRow {
	name string
}

struct JoinPost {
	Post
	join PinnedRow @[laravel.model.Join]
}

struct PinnedRow {
	pinned bool
}

fn test_model_rule_mistakes() {
	// an unknown column (V's unique_on and exists_on take one column, so
	// Go's check of two is the compiler's)
	if _ := rule_column[Post]('unique', 'bogus') {
		assert false
	} else {
		assert err.msg().contains('has no column "bogus"'), err.msg()
	}
	if _ := RuleLookup[Post]{}.where('bogus', 1) {
		assert false
	} else {
		assert err.msg().contains('has no column "bogus"'), err.msg()
	}
	// a column inferred from a field that the model doesn't have
	if _ := inferred_rule_column[Post]('new_slug') {
		assert false
	} else {
		assert err.msg().contains('inferred the column "new_slug" from the field "new_slug"'), err.msg()
	}
	// a struct that isn't a model, and a join-row type
	if _ := rule_column[NoIdRow]('unique', '') {
		assert false
	} else {
		assert err.msg().contains('has no id column'), err.msg()
	}
	if _ := rule_column[JoinPost]('exists', '') {
		assert false
	} else {
		assert err.msg().contains('not a join-row wrapper'), err.msg()
	}
}

struct HighBitForm {
pub mut:
	exists_id u64
	unique_id u64
}

fn test_model_unique_and_exists_reject_a_high_bit_u64_without_a_database_error() {
	for ctx in contexts() {
		f := HighBitForm{
			exists_id: max_u64
			unique_id: max_u64
		}
		errs := validation.validate(ctx, &f, rule.field(&f.exists_id, exists[Post]()),
			rule.field(&f.unique_id, unique_on[Post]('id')))!
		assert errs.messages('exists_id').len > 0 && errs.messages('unique_id').len > 0, 'expected both to fail, got ${errs}'
	}
}

struct BoundIdsForm {
pub mut:
	rule_unique_id  i64
	rule_exists_id  i64
	model_unique_id i64
	model_exists_id i64
	slug            string
}

fn test_direct_struct_unique_and_exists_validate_bound_values() {
	for ctx in contexts() {
		hello := query[Post]().where_eq('slug', 'hello').first(ctx)!
		f := BoundIdsForm{
			rule_unique_id:  hello.id
			rule_exists_id:  hello.id
			model_unique_id: 999999
			model_exists_id: hello.id
			slug:            'brand-new-slug'
		}
		errs := validation.validate(ctx, &f, rule.field(&f.rule_unique_id, rule.unique('modeltest_posts',
			'id')), rule.field(&f.rule_exists_id, rule.exists('modeltest_posts', 'id')),
			rule.field(&f.model_unique_id, unique_on[Post]('id')), rule.field(&f.model_exists_id,
			exists[Post]()), rule.field(&f.slug, rule.unique('modeltest_posts', 'slug')))!
		assert errs.messages('rule_unique_id').len == 1, 'expected rule_unique_id ${hello.id} to fail, got ${errs}'
		for field in ['rule_exists_id', 'model_unique_id', 'model_exists_id', 'slug'] {
			assert errs.messages(field).len == 0, 'expected ${field} to pass, got ${errs.messages(field)}'
		}
	}
}

struct CaseSlugForm {
pub mut:
	model_slug   string
	rule_slug    string
	ignored_slug string
	fresh_slug   string
}

fn test_unique_ignore_case_across_dialects() {
	for ctx in contexts() {
		hello := query[Post]().where_eq('slug', 'hello').first(ctx)!
		f := CaseSlugForm{
			model_slug:   'HELLO'
			rule_slug:    'Hello'
			ignored_slug: 'HELLO'
			fresh_slug:   'Different-Slug'
		}
		errs := validation.validate(ctx, &f, rule.field(&f.model_slug, unique_on[Post]('slug').ignore_case()),
			rule.field(&f.rule_slug, rule.unique('modeltest_posts', 'slug').ignore_case()),
			rule.field(&f.ignored_slug, unique_on[Post]('slug').ignore_case().ignore(hello)),
			rule.field(&f.fresh_slug, unique_on[Post]('slug').ignore_case()))!
		assert errs.messages('model_slug').len == 1, 'model_slug: ${errs}'
		assert errs.messages('rule_slug').len == 1, 'rule_slug: ${errs}'
		assert errs.messages('ignored_slug').len == 0, 'ignored_slug: ${errs}'
		assert errs.messages('fresh_slug').len == 0, 'fresh_slug: ${errs}'
	}
}

// Heard records the model events that listeners heard.
@[heap]
struct Heard {
mut:
	lines []string
}

fn (mut h Heard) add(line string) {
	h.lines << line
}

fn value_shown(v db.Value) string {
	return match v {
		string { v }
		i64 { v.str() }
		int { v.str() }
		db.Null { 'NULL' }
		else { v.str() }
	}
}

// listening returns ctx with listeners that record each model event of a
// Post, as "created Hello", "updated Hello: title Hello→Hi" or "deleted
// Hello".
fn listening(ctx context.Context, heard &Heard) context.Context {
	return event.with_dispatcher(ctx, event.new([
		event.listen(fn [heard] (_ context.Context, e Created[Post]) ! {
			mut h := unsafe { heard }
			h.add('created ${e.model.title}')
		}),
		event.listen(fn [heard] (_ context.Context, e Updated[Post]) ! {
			mut line := 'updated ${e.model.title}:'
			for change in e.changes {
				if change.column != 'updated_at' {
					line += ' ${change.column} ${value_shown(change.before)}→${value_shown(change.after)}'
				}
			}
			mut h := unsafe { heard }
			h.add(line)
		}),
		event.listen(fn [heard] (_ context.Context, e Deleted[Post]) ! {
			mut h := unsafe { heard }
			h.add('deleted ${e.model.title}')
		}),
	]))
}

fn test_writes_of_one_model_dispatch_model_events() {
	for base in contexts() {
		heard := &Heard{}
		ctx := listening(base, heard)

		mut post := Post{
			title: 'Events'
			slug:  'events'
		}
		create(ctx, mut post)!
		update(ctx, mut post, {
			'title': 'Listeners'
			'votes': 0
		})!
		post.votes = 7
		save(ctx, mut post)!
		delete(ctx, post)!
		first_or_create[Post](ctx, {
			'slug': 'hello'
		}, {
			'title': 'Not created'
		})!
		update_or_create[Post](ctx, {
			'slug': 'new'
		}, {
			'title': 'New'
		})!
		update_or_create[Post](ctx, {
			'slug': 'new'
		}, {
			'title': 'Renamed'
		})!
		db.table('modeltest_posts').where('slug', '=', 'hello').update(ctx, {
			'votes': 1
		})!
		mut quiet := Post{
			title: 'Quiet'
			slug:  'quiet'
		}
		create(event.muted(ctx), mut quiet)!

		assert heard.lines == [
			'created Events',
			'updated Listeners: title Events→Listeners',
			'updated Listeners: votes 0→7',
			'deleted Listeners',
			'created New',
			'updated Renamed: title New→Renamed',
		]
	}
}

fn test_model_events_wait_for_the_transaction_to_commit() {
	for base in contexts() {
		heard := &Heard{}
		ctx := event.with_dispatcher(base, event.new([
			event.listen(fn [heard] (_ context.Context, e Created[Post]) ! {
				mut h := unsafe { heard }
				h.add('created ${e.model.title}')
			}),
			event.listen_at_dispatch(fn [heard] (ctx context.Context, e Created[Post]) ! {
				mut h := unsafe { heard }
				h.add('reserved ${e.model.title}')
				db.table('modeltest_tickets').insert(ctx, {
					'priority': 1
				})!
			}),
		]))

		db.transaction(ctx, fn [heard] (ctx context.Context) ! {
			mut post := Post{
				title: 'Committed'
				slug:  'committed'
			}
			create(ctx, mut post)!
			assert heard.lines == ['reserved Committed'], 'before the commit, heard ${heard.lines}'
		})!
		db.transaction(ctx, fn (ctx context.Context) ! {
			mut post := Post{
				title: 'Rolled back'
				slug:  'rolled-back'
			}
			create(ctx, mut post)!
			return error('failed')
		}) or {}

		assert heard.lines == ['reserved Committed', 'created Committed', 'reserved Rolled back']
		tickets := db.table('modeltest_tickets').count(ctx)!
		assert tickets == 1, 'found ${tickets} tickets, want the rolled-back listener\'s write rolled back'
	}
}
