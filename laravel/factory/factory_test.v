module factory

import context
import os
import time
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.model
import laravel.schema

// These are the Go port's factory/factory_test.go tests.

struct User {
pub mut:
	id         i64
	name       string
	email      string
	created_at time.Time
	updated_at time.Time

	posts ?[]Post @[laravel.model.HasMany]
}

fn (u User) table_name() string {
	return 'factorytest_users'
}

struct Post {
pub mut:
	id         i64
	user_id    i64
	title      string
	created_at time.Time
	updated_at time.Time

	user     ?&User     @[laravel.model.BelongsTo]
	comments ?[]Comment @[laravel.model.HasMany]
	tags     ?[]Tag     @[laravel.model.BelongsToMany(table: 'factorytest_post_tag', parent_column: 'post_id', related_column: 'tag_id')]
	notes    ?[]Note    @[laravel.model.MorphMany(name: 'notable')]
}

fn (p Post) table_name() string {
	return 'factorytest_posts'
}

struct Comment {
pub mut:
	id      i64
	post_id i64
	user_id i64
	body    string

	post ?&Post @[laravel.model.BelongsTo]
	user ?&User @[laravel.model.BelongsTo]
}

fn (c Comment) table_name() string {
	return 'factorytest_comments'
}

struct Tag {
pub mut:
	id   i64
	name string
}

fn (t Tag) table_name() string {
	return 'factorytest_tags'
}

fn users() Factory[User] {
	return new(fn (fake &Faker) User {
		return User{
			name:  fake.name()
			email: fake.unique().email()
		}
	})
}

fn posts() Factory[Post] {
	return for_factory(new(fn (fake &Faker) Post {
		return Post{
			title: fake.sentence()
		}
	}), 'user', users())
}

fn comments() Factory[Comment] {
	return for_factory(for_factory(new(fn (fake &Faker) Comment {
		return Comment{
			body: fake.sentence()
		}
	}), 'post', posts()), 'user', users())
}

fn tags() Factory[Tag] {
	return new(fn (fake &Faker) Tag {
		return Tag{
			name: fake.unique().word()
		}
	})
}

// databases returns a context for SQLite in memory and for each server
// whose URL is set, with empty tables for the blog's models and a faker
// seeded with 1.
fn databases() []context.Context {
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
					url:             url
					max_connections: 1
				}
			}
		) or { panic(err) }
		mut bg := context.background()
		ctx := db.with_database(bg, database)
		for table in ['factorytest_post_tag', 'factorytest_tags', 'factorytest_comments',
			'factorytest_posts', 'factorytest_users'] {
			schema.drop_if_exists(ctx, table) or { panic(err) }
		}
		schema.create(ctx, 'factorytest_users', fn (mut table schema.Blueprint) {
			table.id()
			table.string('name')
			table.string('email').unique()
			table.timestamps()
		}) or { panic(err) }
		schema.create(ctx, 'factorytest_posts', fn (mut table schema.Blueprint) {
			table.id()
			table.foreign_id('user_id')
			table.string('title')
			table.timestamps()
		}) or { panic(err) }
		schema.create(ctx, 'factorytest_comments', fn (mut table schema.Blueprint) {
			table.id()
			table.foreign_id('post_id')
			table.foreign_id('user_id')
			table.string('body')
		}) or { panic(err) }
		schema.create(ctx, 'factorytest_tags', fn (mut table schema.Blueprint) {
			table.id()
			table.string('name').unique()
		}) or { panic(err) }
		schema.create(ctx, 'factorytest_post_tag', fn (mut table schema.Blueprint) {
			table.foreign_id('post_id')
			table.foreign_id('tag_id')
			table.boolean('pinned').default(false)
		}) or { panic(err) }
		out << with_faker(ctx, &Faker{
			seed: 1
		})
	}
	return out
}

fn count(ctx context.Context, table string) int {
	return int(db.table(table).count(ctx) or { panic(err) })
}

fn user_of(p Post) User {
	user := p.user or { return User{} }
	return *user
}

fn test_for_gives_each_model_a_parent() {
	for ctx in databases() {
		created := posts().create_many(ctx, 3)!
		assert count(ctx, 'factorytest_users') == 3, "three posts created ${count(ctx, 'factorytest_users')} users, want a user of each post's own"
		for post in created {
			assert post.user_id != 0 && user_of(post).id == post.user_id, 'a post is ${post}'
		}
		assert created[0].user_id != created[1].user_id

		// A model that exists creates no user, and a state that sets the
		// foreign key skips the parent.
		owner := user_of(created[0])
		mine := for_model(posts(), 'user', owner).create_many(ctx, 2)!
		assert mine[1].user_id == owner.id && user_of(mine[1]).name == owner.name
		posts().create_with(ctx, [fn [owner] (mut p Post) {
			p.user_id = owner.id
		}])!
		assert count(ctx, 'factorytest_users') == 3
	}
}

fn test_has_creates_nested_children() {
	for ctx in databases() {
		writers := has(users(), 'posts', 2, has(posts(), 'comments', 3, comments()))
		created := writers.create_many(ctx, 2)!
		for user in created {
			held := user.posts or { [] }
			assert held.len == 2, 'a user holds ${held.len} posts, want 2'
			for post in held {
				post_comments := post.comments or { [] }
				assert post.user_id == user.id && user_of(post).id == user.id
					&& post_comments.len == 3, 'a post is ${post}'
				for comment in post_comments {
					assert comment.post_id == post.id
				}
			}
		}
		// The posts' parent factory skips its user, and the comments' skips
		// its post, since has sets those keys, but each comment gets an
		// author.
		got := [count(ctx, 'factorytest_users'), count(ctx, 'factorytest_posts'),
			count(ctx, 'factorytest_comments')]
		assert got == [2 + 12, 4, 12]
	}
}

fn test_has_links_belongs_to_many_children_with_their_join_rows() {
	for ctx in databases() {
		owner := users().create(ctx)!
		post := has_with(for_model(posts(), 'user', owner), 'tags', 2, tags(), fn (i int) db.Values {
			return {
				'pinned': db.Value(i == 0)
			}
		}).create(ctx)!
		assert (post.tags or { [] }).len == 2
		flags := db.table('factorytest_post_tag').where('post_id', '=', post.id).order_by('tag_id').pluck[bool](ctx,
			'pinned')!
		assert flags == [true, false]

		shared := tags().create_many(ctx, 2)!
		tagged := attach(for_model(posts(), 'user', owner), 'tags', [shared[0].id, shared[1].id]).create_many(ctx,
			3)!
		assert (tagged[2].tags or { [] }).len == 2
		assert count(ctx, 'factorytest_post_tag') == 2 + 6
		assert count(ctx, 'factorytest_tags') == 4
	}
}

fn test_recycle_reaches_the_parents_of_parents() {
	for ctx in databases() {
		user := users().create(ctx)!
		created := recycle(comments(), [user]).create_many(ctx, 3)!
		assert count(ctx, 'factorytest_users') == 1
		for comment in created {
			post := comment.post or { panic('the comment holds no post') }
			assert comment.user_id == user.id && post.user_id == user.id
		}

		// recycle takes a list, and picks a model of the parent's type.
		more := users().create_many(ctx, 2)!
		recycled := recycle(posts(), more).create_many(ctx, 4)!
		for post in recycled {
			assert post.user_id == more[0].id || post.user_id == more[1].id
		}
		assert count(ctx, 'factorytest_users') == 3
	}
}

@[heap]
struct Seen {
mut:
	counts []int
}

fn test_after_creating_sees_the_children_and_rolls_back_on_error() {
	for ctx in databases() {
		seen := &Seen{}
		counting := has(users(), 'posts', 2, posts()).after_creating(fn [seen] (ctx context.Context, mut user User) ! {
			mut s := unsafe { seen }
			s.counts << (user.posts or { [] }).len
			model.update(ctx, mut user, {
				'name': 'Has posts'
			})!
		})
		user := counting.create(ctx)!
		assert seen.counts == [2] && user.name == 'Has posts'

		failing := counting.after_creating(fn (_ context.Context, mut _ User) ! {
			return error('no room')
		})
		if _ := failing.create_many(ctx, 2) {
			assert false, 'create_many with a failing callback succeeded'
		} else {
			assert err.msg() == 'no room'
		}
		assert count(ctx, 'factorytest_users') == 1 && count(ctx, 'factorytest_posts') == 2
	}
}

fn test_a_failed_child_rolls_back_the_whole_create() {
	for ctx in databases() {
		same_name := tags().state(fn (_ &Faker, mut tag Tag) {
			tag.name = 'go'
		})
		if _ := has(posts(), 'tags', 2, same_name).create(ctx) {
			assert false, 'two tags with one name were created'
		} else {
			assert db.is_unique_violation(err), err.msg()
		}
		for table in ['factorytest_users', 'factorytest_posts', 'factorytest_tags',
			'factorytest_post_tag'] {
			assert count(ctx, table) == 0, '${table} has rows after the failed create'
		}
	}
}

fn test_insert_many_writes_rows_with_parents_that_exist() {
	for ctx in databases() {
		post := posts().create(ctx)!
		author := user_of(post)
		recycle(recycle(comments(), [author]), [post]).insert_many(ctx, 12_000)!
		n := db.table('factorytest_comments').where('post_id', '=', post.id).where('user_id',
			'=', author.id).count(ctx)!
		assert n == 12_000

		if _ := comments().insert_many(ctx, 2) {
			assert false, 'insert_many with a parent factory succeeded'
		} else {
			assert err.msg().contains('recycle'), err.msg()
		}
		if _ := has(users(), 'posts', 1, posts()).insert_many(ctx, 1) {
			assert false, 'insert_many with has succeeded'
		}
		assert count(ctx, 'factorytest_comments') == 12_000
	}
}

fn test_sequence_counts_from_zero_in_each_call() {
	for ctx in databases() {
		numbered := users().sequence(fn (_ &Faker, mut user User, i int) {
			user.name = ['Taylor', 'Abigail', 'Nuno'][i % 3]
		})
		for _ in 0 .. 2 {
			created := numbered.create_many(ctx, 2)!
			assert created[0].name == 'Taylor' && created[1].name == 'Abigail'
		}
	}
}

fn test_make_creates_no_parents() {
	ctx := with_faker(context.background(), &Faker{})
	post := posts().make(ctx)
	assert post.user_id == 0 && post.user == none
	owner := User{
		id:   42
		name: 'Taylor'
	}
	with_owner := for_model(posts(), 'user', owner).make(ctx)
	assert with_owner.user_id == 42 && user_of(with_owner).name == 'Taylor'
}

struct HasOneProfile {
pub mut:
	id      i64
	user_id i64
	bio     string
}

fn (p HasOneProfile) table_name() string {
	return 'factorytest_profiles'
}

struct HasOneUser {
pub mut:
	id   i64
	name string

	profile ?&HasOneProfile @[laravel.model.HasOne(foreign_key: 'user_id')]
}

fn (u HasOneUser) table_name() string {
	return 'factorytest_has_one_users'
}

fn test_has_one_and_attach_models() {
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url: 'sqlite::memory:'
			}
		}
	)!
	mut bg := context.background()
	ctx := db.with_database(bg, database)
	for statement in [
		'create table factorytest_has_one_users (id integer primary key autoincrement, name text not null)',
		'create table factorytest_profiles (id integer primary key autoincrement, user_id integer not null, bio text not null)',
		'create table factorytest_users (id integer primary key autoincrement, name text not null, email text not null, created_at text, updated_at text)',
		'create table factorytest_posts (id integer primary key autoincrement, user_id integer not null, title text not null, created_at text, updated_at text)',
		'create table factorytest_tags (id integer primary key autoincrement, name text not null)',
		'create table factorytest_post_tag (post_id integer not null, tag_id integer not null)',
	] {
		db.exec(ctx, statement)!
	}

	profile_factory := new(fn (_ &Faker) HasOneProfile {
		return HasOneProfile{
			bio: 'Laravel dev'
		}
	})
	user_factory := new(fn (_ &Faker) HasOneUser {
		return HasOneUser{
			name: 'Taylor'
		}
	})
	user := has_one(user_factory, 'profile', profile_factory).create(ctx)!
	profile := user.profile or { panic('has_one created no profile') }
	assert profile.bio == 'Laravel dev' && profile.user_id == user.id

	tag_factory := new(fn (f &Faker) Tag {
		return Tag{
			name: f.word()
		}
	})
	created_tags := tag_factory.create_many(ctx, 2)!
	author_factory := new(fn (f &Faker) User {
		return User{
			name:  f.name()
			email: f.unique().email()
		}
	})
	post_factory := for_factory(new(fn (f &Faker) Post {
		return Post{
			title: f.sentence()
		}
	}), 'user', author_factory)
	mut post := attach(post_factory, 'tags', created_tags).create(ctx)!
	assert (post.tags or { [] }).len == 2
	model.load(ctx, mut post, ['tags'])!
	assert (post.tags or { [] }).len == 2
}

// The Go port's factory/morph_test.go tests.

type Notable = Post | Video

struct Video {
pub mut:
	id   i64
	name string

	notes ?[]Note @[laravel.model.MorphMany(name: 'notable')]
	tags  ?[]Tag  @[laravel.model.MorphToMany(name: 'taggable', table: 'factorytest_taggables')]
}

fn (v Video) table_name() string {
	return 'factorytest_videos'
}

struct Note {
pub mut:
	id           i64
	body         string
	notable_type string
	notable_id   i64

	notable ?Notable @[laravel.model.MorphTo]
}

fn (n Note) table_name() string {
	return 'factorytest_notes'
}

fn videos() Factory[Video] {
	return new(fn (fake &Faker) Video {
		return Video{
			name: fake.sentence()
		}
	})
}

fn notes() Factory[Note] {
	return for_factory(new(fn (fake &Faker) Note {
		return Note{
			body: fake.sentence()
		}
	}), 'notable', posts())
}

// morph_databases returns databases' contexts, with tables for videos,
// notes and the tags of videos.
fn morph_databases() []context.Context {
	mut out := []context.Context{}
	for ctx in databases() {
		for table in ['factorytest_taggables', 'factorytest_notes', 'factorytest_videos'] {
			schema.drop_if_exists(ctx, table) or { panic(err) }
		}
		schema.create(ctx, 'factorytest_videos', fn (mut table schema.Blueprint) {
			table.id()
			table.string('name')
		}) or { panic(err) }
		schema.create(ctx, 'factorytest_notes', fn (mut table schema.Blueprint) {
			table.id()
			table.string('body')
			table.morphs('notable')
		}) or { panic(err) }
		schema.create(ctx, 'factorytest_taggables', fn (mut table schema.Blueprint) {
			table.foreign_id('tag_id')
			table.morphs('taggable')
		}) or { panic(err) }
		out << ctx
	}
	return out
}

// owner names the model a note holds, such as video 1.
fn owner(n ?Notable) string {
	notable := n or { return 'none' }
	return match notable {
		Post { 'post ${notable.id}' }
		Video { 'video ${notable.id}' }
	}
}

fn test_for_gives_a_morph_to_relationship_its_parent() {
	for ctx in morph_databases() {
		made := for_factory(notes(), 'notable', videos()).create_many(ctx, 2)!
		assert made[0].notable_type == 'video' && owner(made[0].notable) == 'video ${made[0].notable_id}'
			&& made[0].notable_id != made[1].notable_id, 'the notes hold ${owner(made[0].notable)} and ${owner(made[1].notable)}'
		assert count(ctx, 'factorytest_posts') == 0

		video := videos().create(ctx)!
		on_video := for_model(notes(), 'notable', video).create_many(ctx, 2)!
		want := 'video ${video.id}'
		assert owner(on_video[0].notable) == want && owner(on_video[1].notable) == want

		on_post := notes().create(ctx)!
		assert on_post.notable_type == 'post' && owner(on_post.notable) == 'post ${on_post.notable_id}'

		loose := notes().make(with_faker(context.background(), &Faker{
			seed: 1
		}))
		assert loose.notable == none && loose.notable_id == 0

		for_model(notes(), 'notable', video).insert_many(ctx, 3)!
		on_video_count := model.related[Note, Video](video, 'notes').count(ctx)!
		assert on_video_count == 5
	}
}

fn test_has_creates_children_through_polymorphic_relationships() {
	for ctx in morph_databases() {
		made := has(has(videos(), 'notes', 2, notes()), 'tags', 2, tags()).create_many(ctx, 2)!
		for video in made {
			video_notes := video.notes or { [] }
			assert video_notes.len == 2 && (video.tags or { [] }).len == 2
			for note in video_notes {
				assert note.notable_type == 'video' && note.notable_id == video.id
					&& owner(note.notable) == 'video ${video.id}', 'a note of video ${video.id} holds ${owner(note.notable)}'
			}
		}
		assert count(ctx, 'factorytest_posts') == 0
		types := db.table('factorytest_taggables').pluck[string](ctx, 'taggable_type')!
		assert types == ['video', 'video', 'video', 'video']

		post := has(posts(), 'notes', 1, notes()).create(ctx)!
		post_notes := post.notes or { [] }
		assert post_notes.len == 1 && post_notes[0].notable_type == 'post'
	}
}
