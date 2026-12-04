module main

import time
import lv.db
import lv.db.sqlite
import lv.model

struct Comment {
pub mut:
	id      i64
	post_id i64
	body    string
}

struct Post {
pub mut:
	id           i64
	title        string
	body         ?string
	votes        int
	published_at ?time.Time
	created_at   time.Time
	updated_at   time.Time
	comments     []Comment @[model.HasMany]
}

@[model.Table(name: 'people')]
struct Person {
pub mut:
	id        i64
	full_name string @[model.Column(name: 'name')]
}

fn setup() !&sqlite.Conn {
	mut conn := sqlite.open(':memory:')!
	conn.exec('create table posts (id integer primary key, title text not null, body text, votes integer not null, published_at text, created_at text, updated_at text)', [])!
	conn.exec('create table comments (id integer primary key, post_id integer not null, body text not null)', [])!
	conn.exec('create table people (id integer primary key, name text)', [])!
	return conn
}

fn test_conventions() {
	assert model.table_of[Post]() == 'posts'
	assert model.table_of[Person]() == 'people'
	assert model.columns_of[Post]() == ['id', 'title', 'body', 'votes', 'published_at', 'created_at', 'updated_at']
	assert model.columns_of[Person]() == ['id', 'name']
}

fn test_create_find_query_and_options() {
	mut conn := setup()!
	defer { conn.close() }

	mut a := Post{
		title: 'Draft'
		votes: 3
	}
	model.create(mut conn, mut a)!
	assert a.id == 1
	assert a.created_at.year >= 2026

	pub_at := time.parse('2026-12-01 10:00:00')!
	mut b := Post{
		title:        'Live'
		body:         'Hello'
		votes:        10
		published_at: pub_at
	}
	model.create(mut conn, mut b)!

	got := model.find[Post](mut conn, 1)!
	assert got.title == 'Draft'
	assert got.body == none
	assert got.published_at == none

	live := model.query[Post]().where_not_null('published_at').latest('id').get(mut conn)!
	assert live.len == 1
	assert live[0].body or { '' } == 'Hello'
	assert (live[0].published_at or { time.Time{} }).format_ss() == '2026-12-01 10:00:00'

	model.find[Post](mut conn, 42) or {
		assert err is db.NotFoundError
		assert err.msg() == 'No query results for model `Post` with the key `42`.'
		return
	}
	assert false
}

fn test_column_attribute_and_custom_table() {
	mut conn := setup()!
	defer { conn.close() }
	mut p := Person{
		full_name: 'Taylor'
	}
	model.create(mut conn, mut p)!
	assert db.table('people').first(mut conn)!.get('name') == db.Value('Taylor')
	assert model.find[Person](mut conn, p.id)!.full_name == 'Taylor'
}

fn test_eager_loading_has_many_in_one_query() {
	mut conn := setup()!
	defer { conn.close() }
	for t in ['one', 'two', 'three'] {
		mut p := Post{
			title: t
		}
		model.create(mut conn, mut p)!
	}
	for pair in [[i64(1), 1], [i64(1), 2], [i64(3), 3]] {
		db.insert(mut conn, 'comments', ['post_id', 'body'], [db.Value(pair[0]), 'c${pair[1]}'])!
	}
	posts := model.query[Post]().with_('comments').get(mut conn)!
	assert posts[0].comments.map(it.body) == ['c1', 'c2']
	assert posts[1].comments.len == 0
	assert posts[2].comments.map(it.body) == ['c3']
}
