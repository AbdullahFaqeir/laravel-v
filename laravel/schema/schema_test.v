module schema

import context
import laravel.db
import laravel.db.sqlite

fn memory() context.Context {
	d := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	) or { panic(err) }
	mut bg := context.background()
	return db.with_database(bg, d)
}

fn users_table(mut table Blueprint) {
	table.id()
	table.string('name')
	table.string('email').unique()
	table.timestamp('email_verified_at').nullable()
	table.string('password')
	table.remember_token()
	table.timestamps()
}

fn posts_table(mut table Blueprint) {
	table.id()
	table.foreign_id('user_id').constrained().cascade_on_delete()
	table.string('title').length(120)
	table.text('body').nullable()
	table.integer('votes').default(0)
	table.boolean('featured').default(false)
	table.string('status').default("it's draft")
	table.decimal('price', 10, 2).nullable()
	table.enumeration('kind', 'article', 'video').default('article')
	table.json('meta').nullable()
	table.timestamp('published_at').nullable()
	table.timestamp('seen_at').use_current()
	table.timestamps()
	table.index('user_id', 'published_at')
}

fn created(table string, define fn (mut table Blueprint), d db.Dialect) []string {
	mut b := &Blueprint{
		table: table
	}
	define(mut b)
	return b.create_sql(d) or { ['error: ${err.msg()}'] }
}

fn test_create_users_on_each_database() {
	assert created('users', users_table, .sqlite) == [
		'create table "users" ("id" integer primary key autoincrement not null, "name" varchar not null, "email" varchar not null, "email_verified_at" datetime null, "password" varchar not null, "remember_token" varchar null, "created_at" datetime null, "updated_at" datetime null)',
		'create unique index "users_email_unique" on "users" ("email")',
	]
	assert created('users', users_table, .postgres) == [
		'create table "users" ("id" bigserial not null primary key, "name" varchar(255) not null, "email" varchar(255) not null, "email_verified_at" timestamp(6) without time zone null, "password" varchar(255) not null, "remember_token" varchar(100) null, "created_at" timestamp(6) without time zone null, "updated_at" timestamp(6) without time zone null)',
		'create unique index "users_email_unique" on "users" ("email")',
	]
	assert created('users', users_table, .mysql) == [
		'create table `users` (`id` bigint unsigned not null auto_increment primary key, `name` varchar(255) not null, `email` varchar(255) not null, `email_verified_at` datetime(6) null, `password` varchar(255) not null, `remember_token` varchar(100) null, `created_at` datetime(6) null, `updated_at` datetime(6) null)',
		'create unique index `users_email_unique` on `users` (`email`)',
	]
}

fn test_create_posts_types_defaults_and_keys() {
	pg := created('posts', posts_table, .postgres)
	assert pg[0] == 'create table "posts" ("id" bigserial not null primary key, "user_id" bigint not null, "title" varchar(120) not null, "body" text null, "votes" integer not null default 0, "featured" boolean not null default false, "status" varchar(255) not null default \'it\'\'s draft\', "price" decimal(10, 2) null, "kind" varchar(255) check ("kind" in (\'article\', \'video\')) not null default \'article\', "meta" json null, "published_at" timestamp(6) without time zone null, "seen_at" timestamp(6) without time zone not null default current_timestamp(6), "created_at" timestamp(6) without time zone null, "updated_at" timestamp(6) without time zone null, constraint "posts_user_id_foreign" foreign key ("user_id") references "users" ("id") on delete cascade)'
	assert pg[1] == 'create index "posts_user_id_published_at_index" on "posts" ("user_id", "published_at")'
	my := created('posts', posts_table, .mysql)[0]
	assert my.contains('`user_id` bigint unsigned not null')
	assert my.contains('`featured` tinyint(1) not null default 0')
	assert my.contains("`kind` enum('article', 'video') not null default 'article'")
	assert my.contains('constraint `posts_user_id_foreign` foreign key (`user_id`) references `users` (`id`) on delete cascade')
	lite := created('posts', posts_table, .sqlite)[0]
	assert lite.contains('"price" numeric null')
	assert lite.contains('"seen_at" datetime not null default current_timestamp')
}

fn test_composite_primary_keys_names_and_mistakes() {
	pivot := fn (mut table Blueprint) {
		table.foreign_id('role_id')
		table.foreign_id('user_id')
		table.primary('role_id', 'user_id')
		table.unique('user_id', 'role_id').name('one_role_each')
		table.foreign('role_id').references('roles').null_on_delete().name('fk_role')
	}
	assert created('role_user', pivot, .postgres) == [
		'create table "role_user" ("role_id" bigint not null, "user_id" bigint not null, primary key ("role_id", "user_id"), constraint "fk_role" foreign key ("role_id") references "roles" ("id") on delete set null)',
		'create unique index "one_role_each" on "role_user" ("user_id", "role_id")',
	]
	assert created('empty', fn (mut table Blueprint) {}, .sqlite) == [
		'error: schema: the table empty needs at least one column',
	]
	assert created('bad', fn (mut table Blueprint) {
		table.id()
		table.foreign('x')
	}, .sqlite)[0].contains("doesn't say what it references")
}

fn test_tables_work_on_sqlite() {
	ctx := memory()
	create(ctx, 'users', users_table)!
	create(ctx, 'posts', posts_table)!
	assert tables(ctx)! == ['posts', 'users']
	assert has_table(ctx, 'posts')! && !has_table(ctx, 'comments')!
	assert columns(ctx, 'users')! == ['id', 'name', 'email', 'email_verified_at', 'password',
		'remember_token', 'created_at', 'updated_at']

	user := db.table('users').insert_get_id(ctx, {
		'name':     'Taylor'
		'email':    'taylor@example.com'
		'password': 'secret'
	})!
	post := db.table('posts').insert_get_id(ctx, {
		'user_id': user
		'title':   'Hello'
	})!
	// the defaults applied
	row := db.rows(ctx, 'select votes, featured, status, kind, seen_at from posts where id = ?',
		post)![0]
	assert row.values[0] == db.Value(i64(0)) && row.values[1] == db.Value(i64(0))
	assert row.values[2] == db.Value("it's draft") && row.values[3] == db.Value('article')
	assert !row.values[4].is_null()

	// constraints are enforced: unique, enum check, and the foreign key
	db.table('users').insert(ctx, {
		'name':     'Dup'
		'email':    'taylor@example.com'
		'password': 'x'
	}) or { assert db.failure_of(err) == .unique_violation }
	db.table('posts').insert(ctx, {
		'user_id': user
		'title':   'Bad kind'
		'kind':    'podcast'
	}) or { assert db.failure_of(err) == .check_violation }
	db.table('posts').insert(ctx, {
		'user_id': 999
		'title':   'Orphan'
	}) or { assert db.failure_of(err) == .foreign_key_violation }
	assert db.table('posts').count(ctx)! == 1
	// deleting the user cascades to the post
	db.table('users').where_eq('id', user).delete(ctx)!
	assert db.table('posts').count(ctx)! == 0
}

fn test_alter_rename_and_drop_on_sqlite() {
	ctx := memory()
	create(ctx, 'users', users_table)!
	alter(ctx, 'users', fn (mut table Blueprint) {
		table.integer('votes').default(0)
		table.string('nickname').nullable().index()
		table.rename_column('name', 'full_name')
		table.drop_column('remember_token')
	})!
	assert columns(ctx, 'users')! == ['id', 'full_name', 'email', 'email_verified_at', 'password',
		'created_at', 'updated_at', 'votes', 'nickname']
	assert has_column(ctx, 'users', 'votes')! && !has_column(ctx, 'users', 'name')!
	alter(ctx, 'users', fn (mut table Blueprint) {
		table.drop_index('users_nickname_index')
		table.drop_unique('users_email_unique')
	})!
	rename(ctx, 'users', 'members')!
	assert tables(ctx)! == ['members']
	drop(ctx, 'members')!
	drop_if_exists(ctx, 'members')!
	drop(ctx, 'members') or {
		assert err.msg().contains('no such table')
		// SQLite can't change keys in place, and says so
		create(ctx, 'posts', fn (mut table Blueprint) {
			table.id()
			table.big_integer('user_id')
		})!
		alter(ctx, 'posts', fn (mut table Blueprint) {
			table.foreign('user_id').references('users')
		}) or {
			assert err.msg().contains("SQLite can't add a foreign key")
			return
		}
	}
	assert false
}

fn test_drop_all_tables() {
	ctx := memory()
	create(ctx, 'users', users_table)!
	create(ctx, 'posts', posts_table)!
	drop_all_tables(ctx)!
	assert tables(ctx)! == []
}

fn test_alter_sql_on_postgres_and_mysql() {
	mut b := &Blueprint{
		table: 'posts'
	}
	b.string('slug').nullable().unique()
	b.rename_column('body', 'content')
	b.drop_column('legacy')
	b.drop_foreign('posts_user_id_foreign')
	b.drop_index('posts_votes_index')
	b.foreign_id('team_id').nullable().references('teams').null_on_delete()
	assert b.alter_sql(.postgres)! == [
		'alter table "posts" rename column "body" to "content"',
		'alter table "posts" drop constraint "posts_user_id_foreign"',
		'drop index "posts_votes_index"',
		'alter table "posts" drop column "legacy"',
		'alter table "posts" add column "slug" varchar(255) null',
		'alter table "posts" add column "team_id" bigint null',
		'create unique index "posts_slug_unique" on "posts" ("slug")',
		'alter table "posts" add constraint "posts_team_id_foreign" foreign key ("team_id") references "teams" ("id") on delete set null',
	]
	my := b.alter_sql(.mysql)!
	assert my[1] == 'alter table `posts` drop foreign key `posts_user_id_foreign`'
	assert my[2] == 'alter table `posts` drop index `posts_votes_index`'
}
