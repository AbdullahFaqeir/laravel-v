module model

import context
import os
import time
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite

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
	for ctx in contexts() {
		mut posts := [Post{
			title: 'One'
			slug:  'one'
		}, Post{
			title: 'Two'
			slug:  'two'
		}]
		create_many(ctx, mut posts)!
		assert posts[0].id != 0 && posts[1].id == posts[0].id + 1 && posts[1].status == 'draft'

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
