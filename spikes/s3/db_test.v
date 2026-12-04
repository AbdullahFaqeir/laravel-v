module main

import lv.db
import lv.db.sqlite

fn test_typed_values_and_query_builder() {
	mut conn := sqlite.open(':memory:')!
	defer { conn.close() }
	conn.exec('create table posts (id integer primary key, title text, score real, body text, data blob)', [])!
	db.insert(mut conn, 'posts', ['title', 'score', 'body', 'data'], [db.Value('a'), 1.5, db.Null{}, []u8{len: 3, init: u8(index)}])!
	db.insert(mut conn, 'posts', ['title', 'score', 'body'], [db.Value('b'), 2.0, ''])!
	r := db.insert(mut conn, 'posts', ['title', 'score', 'body'], [db.Value("c'; drop table posts; --"), 3.0, 'x'])!
	assert r.last_id == 3

	rows := db.table('posts').where_null('body').get(mut conn)!
	assert rows.len == 1
	assert rows[0].get('title') == db.Value('a')
	assert rows[0].get('body').is_null()
	assert rows[0].get('data') == db.Value([u8(0), 1, 2])
	assert rows[0].get('score') == db.Value(1.5)

	// '' and NULL are different
	empty := db.table('posts').where_eq('body', '').get(mut conn)!
	assert empty.len == 1 && empty[0].get('title') == db.Value('b')

	// injection attempt stays data
	assert db.table('posts').count(mut conn)! == 3
	evil := db.table('posts').where_eq('id', i64(3)).first(mut conn)!
	assert evil.get('title').to_str().starts_with("c'")

	q := db.table('posts').where('score', '>', 1.0).or_where('title', '=', 'a').latest('id').take(2)
	stmt_sql, args := q.to_select(.sqlite)
	assert stmt_sql == 'select * from "posts" where "score" > ? or "title" = ? order by "id" desc limit 2'
	assert args.len == 2
	pg_sql, _ := q.to_select(.postgres)
	assert pg_sql.contains('"score" > $1 or "title" = $2')
	assert q.get(mut conn)!.len == 2

	in_rows := db.table('posts').where_in('id', [db.Value(i64(1)), i64(3)]).get(mut conn)!
	assert in_rows.len == 2

	upd := db.table('posts').where_eq('id', i64(2)).update(mut conn, ['title'], [db.Value('B')])!
	assert upd.rows_affected == 1
	db.table('posts').where_eq('id', i64(1)).delete(mut conn)!
	assert db.table('posts').count(mut conn)! == 2

	db.table('posts').where_eq('id', i64(99)).first(mut conn) or {
		assert err is db.NotFoundError
		assert err.code() == 404
		return
	}
	assert false
}
