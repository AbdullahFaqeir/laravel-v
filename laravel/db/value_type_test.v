// db.Value read and written when another module's type called Value is
// compiled in, which V 0.5's comptime checks confuse with db.Value.
module main

import context
import laravel.db
import laravel.db.sqlite
import laravel.jinja as _

struct Reading {
	id    i64
	extra db.Value
}

fn test_a_db_value_reads_and_writes_beside_another_modules_value_type() {
	d := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	)!
	mut bg := context.background()
	ctx := db.with_database(bg, d)
	assert db.select_one[db.Value](ctx, 'select 42')! == db.Value(i64(42))
	db.unprepared(ctx, 'create table readings (id integer primary key, extra integer)')!
	db.table('readings').insert(ctx, db.values_of(Reading{
		id:    3
		extra: db.Value(i64(9))
	}))!
	got := db.select_one[Reading](ctx, 'select * from readings')!
	assert got.id == 3
	assert got.extra == db.Value(i64(9))
	assert db.table('readings').pluck[db.Value](ctx, 'extra')! == [db.Value(i64(9))]
}
