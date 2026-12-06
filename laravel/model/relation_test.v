module model

import context
import os
import time
import x.json2
import laravel.pagination
import laravel.db
import laravel.validation
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.event
import laravel.schema

// These are the Go port's relation_test.go tests. A relationship that
// holds one model is an optional reference here, ?&User, and one that
// holds many an optional list, ?[]Comment: none is a relationship that
// isn't loaded.

struct User {
pub mut:
	id    i64
	name  string
	email string

	profile        ?&Profile  @[laravel.model.HasOne]
	articles       ?[]Article @[laravel.model.HasMany]
	articles_count int        @[laravel.model.WithCount]
	authored       ?[]Article @[laravel.model.HasMany(foreign_key: 'author_email', local_key: 'email')]

	popular_articles       ?[]Article @[laravel.model.HasMany(scope: 'popular')]
	popular_articles_count int        @[laravel.model.WithCount]
	highlighted_articles   ?[]Article @[laravel.model.HasMany(scope: 'highlighted')]
	latest_article         ?&Article  @[laravel.model.HasOne(of_many: 'latest')]
	least_voted            ?&Article  @[laravel.model.HasOne(of_many: 'min:votes')]
	latest_unpopular       ?&Article  @[laravel.model.HasOne(of_many: 'latest', scope: 'unpopular')]
	last_edited            ?&Article  @[laravel.model.HasOne(of_many: 'max:editor_id')]

	article_comments         ?[]Comment @[laravel.model.HasManyThrough(through: 'articles.comments')]
	article_comments_count   int        @[laravel.model.WithCount]
	popular_article_comments ?[]Comment @[laravel.model.HasManyThrough(through: 'popular_articles.comments')]
	latest_comment           ?&Comment  @[laravel.model.HasOneThrough(through: 'articles.comments', of_many: 'latest')]

	articles_votes        i64    @[laravel.model.WithSum(of: 'articles.votes')]
	articles_avg_votes    ?f64   @[laravel.model.WithAvg(of: 'articles.votes')]
	articles_min_votes    ?i64   @[laravel.model.WithMin(of: 'articles.votes')]
	articles_max_title    string @[laravel.model.WithMax(of: 'articles.title')]
	has_articles          bool   @[laravel.model.WithExists(of: 'articles')]
	has_profile           ?bool  @[laravel.model.WithExists(of: 'profile')]
	popular_articles_vote i64    @[laravel.model.WithSum(of: 'popular_articles.votes')]
}

fn (u User) table_name() string {
	return 'modeltest_users'
}

struct Profile {
pub mut:
	id      i64
	user_id i64
	bio     string
}

fn (p Profile) table_name() string {
	return 'modeltest_profiles'
}

struct Article {
pub mut:
	id           i64
	user_id      i64
	editor_id    ?i64
	author_email string
	title        string
	votes        i64

	user           ?&User     @[laravel.model.BelongsTo]
	editor         ?&User     @[laravel.model.BelongsTo]
	author         ?&User     @[laravel.model.BelongsTo(foreign_key: 'author_email', owner_key: 'email')]
	comments       ?[]Comment @[laravel.model.HasMany]
	comments_count ?int       @[laravel.model.WithCount]
	tags           ?[]Tag     @[laravel.model.BelongsToMany]
	labels         ?[]Tag     @[laravel.model.BelongsToMany(table: 'modeltest_labels', parent_column: 'post_id', related_column: 'label_id')]
	taggings       ?[]ArticleTag @[laravel.model.BelongsToMany]
	stamped        ?[]StampedTag @[laravel.model.BelongsToMany]
	pinned_tags    ?[]Tag     @[laravel.model.BelongsToMany(scope: 'pinned')]
	has_pinned     ?bool      @[laravel.model.WithExists(of: 'pinned_tags')]
}

fn (a Article) table_name() string {
	return 'modeltest_articles'
}

fn (a Article) scope(name string, q Builder[Article]) ?Builder[Article] {
	return match name {
		'popular' { q.where('votes', '>', 20) }
		'unpopular' { q.where('votes', '<=', 20) }
		'highlighted' { q.where('votes', '>', 20).or_where('title', '=', 'Hello') }
		'recent' { q.latest('id') }
		else { none }
	}
}

struct Comment {
pub mut:
	id         i64
	article_id i64
	user_id    i64
	body       string
	approved   bool

	user ?&User @[laravel.model.BelongsTo]
}

fn (c Comment) table_name() string {
	return 'modeltest_comments'
}

struct Tag {
pub mut:
	id   i64
	name string

	articles ?[]Article @[laravel.model.BelongsToMany]
}

fn (t Tag) table_name() string {
	return 'modeltest_tags'
}

// ArticleTag is a tag of an article, with its row of article_tag.
struct ArticleTag {
	Tag
	join Tagging @[laravel.model.Join]
}

struct Tagging {
	pinned bool
	note   ?string
}

// StampedTag is a tag of an article, with the timestamps of its row of
// article_tag.
struct StampedTag {
	Tag
	join Stamps @[laravel.model.Join]
}

struct Stamps {
	created_at time.Time
	updated_at ?time.Time
}

// JoinedComments wrongly holds join rows through a HasMany relationship.
struct JoinedComments {
	id       i64
	taggings ?[]ArticleTag @[laravel.model.HasMany]
}

fn (t Tag) scope(name string, q Builder[Tag]) ?Builder[Tag] {
	if name == 'pinned' {
		return q.where('article_tag.pinned', '=', true)
	}
	return none
}

// Blog is the rows that fill_blog creates, by name.
struct Blog {
mut:
	ctx     context.Context
	taylor  User
	abigail User
	nuno    User
	hello   Article
	second  Article
	guest   Article
	golang  Tag
	rust    Tag
	php     Tag
}

// connections returns a context for SQLite in memory, and for each
// server whose URL is set.
fn connections() []context.Context {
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
		out << db.with_database(bg, database)
	}
	return out
}

// blogs creates the tables of the relationship tests on each database and
// fills them:
//
//   - Taylor wrote Hello (10 votes, edited by Abigail) and Second (50
//     votes), and has a profile. Abigail wrote Guest (5 votes). Nuno wrote
//     nothing.
//   - Hello's author email is Taylor's, Second's is Abigail's, and Guest's
//     is no user's.
//   - Hello has three comments: Abigail's and Taylor's are approved, and
//     Nuno's isn't. Guest has one approved comment, Taylor's. Second has
//     none.
//   - Hello is tagged go and rust, and Guest go. Hello is labeled php.
fn blogs() []Blog {
	mut out := []Blog{}
	for ctx in connections() {
		out << fill_blog(ctx) or { panic(err) }
	}
	return out
}

fn fill_blog(ctx context.Context) !Blog {
	mut id := 'integer primary key autoincrement'
	mut timestamp := 'datetime'
	dialect := db.dialect_of(ctx)!
	if dialect == .postgres {
		id = 'bigserial primary key'
		timestamp = 'timestamp(6)'
	} else if dialect in [.mysql, .mariadb] {
		id = 'bigint unsigned auto_increment primary key'
		timestamp = 'datetime(6)'
	}
	tables := {
		'article_tag':        'article_id bigint not null, tag_id bigint not null, pinned boolean not null default false, note varchar(255) null, created_at ${timestamp} null, updated_at ${timestamp} null, unique (article_id, tag_id)'
		'modeltest_articles': 'id ${id}, user_id bigint not null, editor_id bigint null, author_email varchar(255) not null, title varchar(255) not null, votes integer not null'
		'modeltest_comments': 'id ${id}, article_id bigint not null, user_id bigint not null, body varchar(255) not null, approved boolean not null'
		'modeltest_labels':   'post_id bigint not null, label_id bigint not null'
		'modeltest_profiles': 'id ${id}, user_id bigint not null, bio varchar(255) not null'
		'modeltest_tags':     'id ${id}, name varchar(255) not null'
		'modeltest_users':    'id ${id}, name varchar(255) not null, email varchar(255) not null'
	}
	for table, columns in tables {
		db.exec(ctx, 'drop table if exists ${table}')!
		db.exec(ctx, 'create table ${table} (${columns})')!
	}

	mut b := Blog{
		ctx:     ctx
		taylor:  User{
			name:  'Taylor'
			email: 'taylor@laravel.com'
		}
		abigail: User{
			name:  'Abigail'
			email: 'abigail@laravel.com'
		}
		nuno:    User{
			name:  'Nuno'
			email: 'nuno@laravel.com'
		}
	}
	create(ctx, mut b.taylor)!
	create(ctx, mut b.abigail)!
	create(ctx, mut b.nuno)!
	mut profile := Profile{
		user_id: b.taylor.id
		bio:     'Creator of Laravel'
	}
	create(ctx, mut profile)!

	b.hello = Article{
		user_id:      b.taylor.id
		editor_id:    b.abigail.id
		author_email: b.taylor.email
		title:        'Hello'
		votes:        10
	}
	b.second = Article{
		user_id:      b.taylor.id
		author_email: b.abigail.email
		title:        'Second'
		votes:        50
	}
	b.guest = Article{
		user_id:      b.abigail.id
		author_email: 'nobody@laravel.com'
		title:        'Guest'
		votes:        5
	}
	create(ctx, mut b.hello)!
	create(ctx, mut b.second)!
	create(ctx, mut b.guest)!

	mut comments := [
		Comment{
			article_id: b.hello.id
			user_id:    b.abigail.id
			body:       'Nice'
			approved:   true
		},
		Comment{
			article_id: b.hello.id
			user_id:    b.nuno.id
			body:       'Spam'
		},
		Comment{
			article_id: b.hello.id
			user_id:    b.taylor.id
			body:       'Thanks'
			approved:   true
		},
		Comment{
			article_id: b.guest.id
			user_id:    b.taylor.id
			body:       'Welcome'
			approved:   true
		},
	]
	create_many(ctx, mut comments)!

	b.golang = Tag{
		name: 'go'
	}
	b.rust = Tag{
		name: 'rust'
	}
	b.php = Tag{
		name: 'php'
	}
	create(ctx, mut b.golang)!
	create(ctx, mut b.rust)!
	create(ctx, mut b.php)!
	db.table('article_tag').insert_many(ctx, [
		db.row({
			'article_id': b.hello.id
			'tag_id':     b.golang.id
		}),
		db.row({
			'article_id': b.hello.id
			'tag_id':     b.rust.id
		}),
		db.row({
			'article_id': b.guest.id
			'tag_id':     b.golang.id
		}),
	])!
	db.table('modeltest_labels').insert(ctx, {
		'post_id':  db.Value(b.hello.id)
		'label_id': b.php.id
	})!
	return b
}

fn in_order(items []string) []string {
	mut out := items.clone()
	out.sort()
	return out
}

// name_of_user returns the name of a user that a relationship holds, or
// '' when it holds none.
fn name_of_user(user ?&User) string {
	if held := user {
		return held.name
	}
	return ''
}

fn bodies(comments ?[]Comment) []string {
	return in_order((comments or { []Comment{} }).map(it.body))
}

fn tag_names(tags ?[]Tag) []string {
	return in_order((tags or { []Tag{} }).map(it.name))
}

fn titles(articles ?[]Article) []string {
	return in_order((articles or { []Article{} }).map(it.title))
}

fn with_authors(q Builder[Article]) Builder[Article] {
	return q.with(['user']).where('title', '<>', '')
}

fn test_a_scope_keeps_the_relationships_it_loads() {
	for b in blogs() {
		articles := query[Article]().scope(with_authors).order_by('id').get(b.ctx)!
		assert name_of_user(articles[0].user) == 'Taylor'
		assert name_of_user(articles[2].user) == 'Abigail'
	}
}

fn test_with_loads_each_kind_of_relationship() {
	for b in blogs() {
		ctx := b.ctx
		articles := query[Article]().with(['user', 'editor', 'author', 'comments.user', 'tags',
			'labels']).order_by('id').get(ctx)!
		hello := articles[0]
		second := articles[1]
		guest := articles[2]

		assert name_of_user(hello.user) == 'Taylor'
		assert name_of_user(second.user) == 'Taylor'
		assert name_of_user(guest.user) == 'Abigail'
		// A null editor_id has no editor.
		assert name_of_user(hello.editor) == 'Abigail'
		assert second.editor == none
		// author matches author_email with a user's email, not an id.
		assert name_of_user(hello.author) == 'Taylor'
		assert name_of_user(second.author) == 'Abigail'
		assert guest.author == none

		assert bodies(hello.comments) == ['Nice', 'Spam', 'Thanks']
		mut both := hello.comments or { []Comment{} }
		both << guest.comments or { []Comment{} }
		assert both.len == 4
		for comment in both {
			user := comment.user or {
				assert false, 'the comment ${comment.body} has no user'
				continue
			}
			assert user.id == comment.user_id
		}
		// Loaded and empty isn't the same as not loaded.
		assert second.comments != none
		assert (second.comments or { [Comment{}] }).len == 0

		assert tag_names(hello.tags) == ['go', 'rust']
		assert tag_names(guest.tags) == ['go']
		// labels come from the join table its attribute names.
		assert tag_names(hello.labels) == ['php']
		assert second.tags != none && second.labels != none
		assert tag_names(second.tags) == [] && tag_names(second.labels) == []

		users := query[User]().with(['profile', 'articles.tags', 'authored']).order_by('id').get(ctx)!
		if profile := users[0].profile {
			assert profile.bio == 'Creator of Laravel'
		} else {
			assert false, 'Taylor has no profile'
		}
		assert users[1].profile == none
		assert titles(users[0].articles) == ['Hello', 'Second']
		assert users[2].articles != none
		assert titles(users[2].articles) == []
		assert titles(users[0].authored) == ['Hello']
		for article in users[0].articles or { []Article{} } {
			if article.title == 'Hello' {
				assert tag_names(article.tags) == ['go', 'rust']
			}
		}
		// What wasn't asked for isn't loaded.
		assert users[0].authored != none && hello.tags != none
		assert (users[0].articles or { []Article{} })[0].user == none

		// Tag's articles are the other side of Article's tags.
		tags := query[Tag]().with(['articles']).where('name', '=', 'go').get(ctx)!
		assert titles(tags[0].articles) == ['Guest', 'Hello']

		// first, find, sole and lazy_by_id load too.
		found := query[Article]().with(['tags']).find(ctx, b.hello.id.str())!
		assert tag_names(found.tags) == ['go', 'rust']
		sole := query[Article]().with(['user']).where('title', '=', 'Guest').sole(ctx)!
		assert name_of_user(sole.user) == 'Abigail'
		mut lazy := []string{}
		mut one := query[Article]().with(['user']).lazy_by_id(ctx, 2)
		for one.next()! {
			lazy << one.row.title + ' by ' + name_of_user(one.row.user)
		}
		assert lazy == ['Hello by Taylor', 'Second by Taylor', 'Guest by Abigail']

		// load and load_many fill models you already have.
		mut again := find[Article](ctx, b.hello.id)!
		assert again.comments == none
		load(ctx, mut again, ['comments.user', 'user'])!
		assert bodies(again.comments) == ['Nice', 'Spam', 'Thanks']
		assert name_of_user(again.user) == 'Taylor'
		mut everyone := query[User]().order_by('id').get(ctx)!
		load_many(ctx, mut everyone, ['articles'])!
		assert everyone.map(titles(it.articles).len) == [2, 1, 0]
	}
}

// failure returns the error of work that fails, and '' when it doesn't.
fn failure(work fn () !) string {
	work() or { return err.msg() }
	return ''
}

fn test_a_relationship_that_isnt_one_is_an_error() {
	for ctx in connections() {
		assert failure(fn [ctx] () ! {
			query[Article]().with(['coments']).get(ctx)!
		}) == 'model: Article has no relationship "coments": its relationships are user, editor, author, comments, tags, labels, taggings, stamped, pinned_tags'
		assert failure(fn [ctx] () ! {
			query[Article]().with(['comments.users']).get(ctx)!
		}) == 'model: Comment has no relationship "users": its relationships are user'
		assert failure(fn [ctx] () ! {
			query[Profile]().with(['user']).get(ctx)!
		}) == 'model: Profile has no relationship "user": it has none, so mark a field such as `comments ?[]Comment @[laravel.model.HasMany]`'
		assert failure(fn [ctx] () ! {
			mut none_yet := []Article{}
			load_many(ctx, mut none_yet, ['coments'])!
		}).starts_with('model: Article has no relationship "coments"')
	}
}

fn top_voted(q Builder[Article]) Builder[Article] {
	return q.with(['comments']).latest('votes').limit(1)
}

fn second_newest_approved(q Builder[Comment]) Builder[Comment] {
	return q.where('approved', '=', true).order_by_desc('id').offset(1).limit(1)
}

fn unapproved(q Builder[Comment]) Builder[Comment] {
	return q.where('approved', '=', false)
}

fn popular(q Builder[Article]) Builder[Article] {
	return q.where('votes', '>', 20)
}

fn rusty(q Builder[Tag]) Builder[Tag] {
	return q.where('name', '=', 'rust')
}

fn test_with_query_constrains_and_limits_each_models_related_models() {
	for b in blogs() {
		ctx := b.ctx
		// Each user gets their own most-voted article, not one between them.
		mut users := with_query(query[User](), 'articles', top_voted).order_by('id').get(ctx)!
		assert users.map(it.name) == ['Taylor', 'Abigail', 'Nuno']
		assert users.map(titles(it.articles)) == [['Second'], ['Guest'], []string{}]
		// The with inside the function loads the comments.
		abigails := users[1].articles or { []Article{} }
		assert abigails.len == 1 && bodies(abigails[0].comments) == ['Welcome']

		articles := with_query(query[Article](), 'comments', second_newest_approved).order_by('id').get(ctx)!
		assert bodies(articles[0].comments) == ['Nice']
		assert articles[2].comments != none && bodies(articles[2].comments) == []

		// A dotted name constrains the last relationship, and loads the
		// ones before it whole.
		users = with_query(query[User](), 'articles.comments', unapproved).order_by('id').get(ctx)!
		for article in users[0].articles or { []Article{} } {
			want := if article.title == 'Hello' { 1 } else { 0 }
			assert (article.comments or { [Comment{}, Comment{}, Comment{}] }).len == want, article.title
		}
		assert titles(users[0].articles) == ['Hello', 'Second']

		mut taylor := find[User](ctx, b.taylor.id)!
		load_query(ctx, mut taylor, 'articles', popular)!
		assert titles(taylor.articles) == ['Second']
		assert failure(fn [ctx] () ! {
			with_query(query[User](), 'articles', unapproved).get(ctx)!
		}) == "model: User's articles are Article models, but with_query was given a function of a model.Builder[Comment]"
	}
}

fn user_names(q Builder[User], ctx context.Context) []string {
	found := q.get(ctx) or { panic(err) }
	return in_order(found.map(it.name))
}

fn article_titles(q Builder[Article], ctx context.Context) []string {
	found := q.get(ctx) or { panic(err) }
	return in_order(found.map(it.title))
}

fn test_has_filters_by_related_models() {
	for b in blogs() {
		ctx := b.ctx
		users := query[User]()
		assert user_names(users.has('articles'), ctx) == ['Abigail', 'Taylor'], 'has'
		assert user_names(users.doesnt_have('articles'), ctx) == ['Nuno'], "doesn't have"
		assert user_names(users.has('profile'), ctx) == ['Taylor'], 'has one'
		assert user_names(where_has(users, 'articles', popular), ctx) == ['Taylor'], 'where has'
		assert user_names(users.has('articles.comments'), ctx) == ['Abigail', 'Taylor'], 'nested has'
		assert user_names(where_has(users, 'articles.comments', unapproved), ctx) == ['Taylor'], 'nested where has'
		assert user_names(users.has('authored'), ctx) == ['Abigail', 'Taylor'], 'has by email'
		assert user_names(users.has('articles').where('name', '<>', 'Taylor'), ctx) == ['Abigail'], 'with other where'
		assert user_names(where_doesnt_have(users, 'articles', popular), ctx) == ['Abigail', 'Nuno'], "where doesn't have"
		assert user_names(where_doesnt_have(users, 'articles.comments', unapproved), ctx) == ['Abigail', 'Nuno'], "nested where doesn't have"
		assert user_names(users.has_count('articles', '>=', 2), ctx) == ['Taylor'], 'has two or more'
		assert user_names(users.has_count('articles', '<', 2), ctx) == ['Abigail', 'Nuno'], 'has fewer than two'
		assert user_names(users.has_count('articles', '=', 0), ctx) == ['Nuno'], 'has none'
		assert user_names(users.has_count('articles', '<>', 1), ctx) == ['Nuno', 'Taylor'], "hasn't exactly one"
		assert user_names(where_has_count(users, 'articles', '=', 1, popular), ctx) == ['Taylor'], 'where has one'
		assert user_names(where_has_count(users, 'articles', '<=', 0, popular), ctx) == ['Abigail', 'Nuno'], 'where has none'
		assert user_names(users.has_count('articles.comments', '>=', 3), ctx) == ['Taylor'], 'nested has three'

		articles := query[Article]()
		assert article_titles(articles.has('editor'), ctx) == ['Hello'], 'belongs to'
		assert article_titles(articles.doesnt_have('editor'), ctx) == ['Guest', 'Second'], "doesn't have a null key"
		assert article_titles(articles.has('tags'), ctx) == ['Guest', 'Hello'], 'belongs to many'
		assert article_titles(articles.doesnt_have('tags'), ctx) == ['Second'], "doesn't belong to many"
		assert article_titles(articles.has_count('tags', '>=', 2), ctx) == ['Hello'], 'belongs to two'
		assert article_titles(articles.has_count('editor', '=', 0), ctx) == ['Guest', 'Second'], 'no editor by count'
		assert article_titles(articles.has('author'), ctx) == ['Hello', 'Second'], 'belongs to by email'
		assert article_titles(where_has(articles, 'tags', rusty), ctx) == ['Hello'], 'where has belongs to many'

		assert failure(fn [ctx] () ! {
			query[User]().has_count('articles', 'like', 2).get(ctx)!
		}) == 'model: a count compares with =, <>, <, <=, >, or >=, not "like"'
		assert failure(fn [ctx] () ! {
			query[User]().has('article').get(ctx)!
		}) .starts_with('model: User has no relationship "article": its relationships are profile, articles, authored, popular_articles')
	}
}

fn guest_or_huge(q Builder[Article]) Builder[Article] {
	return q.where('votes', '>', 1000).or_where('title', '=', 'Guest')
}

fn title_of(article ?&Article) string {
	if held := article {
		return held.title
	}
	return ''
}

fn test_filtered_relationships_hold_the_rows_their_scope_keeps() {
	for b in blogs() {
		ctx := b.ctx
		users := query[User]().with(['popular_articles']).with_count(['popular_articles']).order_by('id').get(ctx)!
		assert users.map(titles(it.popular_articles)) == [['Second'], []string{}, []string{}]
		assert users.map(it.popular_articles_count) == [1, 0, 0]

		assert user_names(query[User]().has('popular_articles'), ctx) == ['Taylor']
		assert article_titles(related[Article, User](b.taylor, 'popular_articles'), ctx) == ['Second']

		// A BelongsToMany scope may compare the join table's columns.
		db.table('article_tag').where('tag_id', '=', b.rust.id).update(ctx, {
			'pinned': true
		})!
		mut hello := b.hello
		load(ctx, mut hello, ['pinned_tags'])!
		assert tag_names(hello.pinned_tags) == ['rust']
	}
}

// Guest has 5 votes, so it isn't a popular article, and an or in a
// constraint must not reach it past the relationship's own conditions.
fn test_an_or_in_a_constraint_stays_inside_the_relationship() {
	for b in blogs() {
		ctx := b.ctx
		assert user_names(where_has(query[User](), 'popular_articles', guest_or_huge), ctx) == []
		assert user_names(where_has_count(query[User](), 'popular_articles', '>=', 1, guest_or_huge), ctx) == []
		loaded := with_query(query[User](), 'popular_articles', guest_or_huge)
		users := with_count_query(loaded, 'popular_articles', guest_or_huge).order_by('id').get(ctx)!
		for user in users {
			assert titles(user.popular_articles) == [] && user.popular_articles_count == 0, user.name
			assert user.popular_articles != none
		}
	}
}

fn test_an_or_in_a_relationship_scope_stays_inside_the_relationship() {
	for b in blogs() {
		ctx := b.ctx
		assert article_titles(related[Article, User](b.abigail, 'highlighted_articles'), ctx) == []
		assert article_titles(related[Article, User](b.taylor, 'highlighted_articles').order_by('id'), ctx) == ['Hello', 'Second']
		users := query[User]().with(['highlighted_articles']).order_by('id').get(ctx)!
		assert users.map(titles(it.highlighted_articles)) == [['Hello', 'Second'], []string{}, []string{}]
		assert user_names(query[User]().has('highlighted_articles'), ctx) == ['Taylor']
	}
}

fn hello_only(q Builder[Article]) Builder[Article] {
	return q.where('title', '=', 'Hello')
}

fn few_votes(q Builder[Article]) Builder[Article] {
	return q.where('votes', '<', 20)
}

fn test_of_many_picks_one_related_model() {
	for b in blogs() {
		ctx := b.ctx
		// An article without an editor is never the last edited.
		mut users := query[User]().with(['latest_article', 'least_voted', 'latest_unpopular', 'last_edited']).order_by('id').get(ctx)!
		picked := users.map([title_of(it.latest_article), title_of(it.least_voted), title_of(it.latest_unpopular), title_of(it.last_edited)])
		assert picked == [['Second', 'Hello', 'Hello', 'Hello'], ['Guest', 'Guest', 'Guest', ''],
			['', '', '', '']]

		// Conditions apply to the article the relationship picked.
		assert user_names(where_has(query[User](), 'latest_article', hello_only), ctx) == []
		users = with_query(query[User](), 'latest_article', few_votes).order_by('id').get(ctx)!
		assert users[0].latest_article == none
		assert title_of(users[1].latest_article) == 'Guest'

		// A tie goes to the key in the same direction, so min:votes picks
		// the smaller key.
		db.table('modeltest_articles').insert(ctx, {
			'user_id':      db.Value(b.abigail.id)
			'author_email': ''
			'title':        'Tie'
			'votes':        5
		})!
		abigail := query[User]().with(['least_voted']).where('name', '=', 'Abigail').first(ctx)!
		assert title_of(abigail.least_voted) == 'Guest'
	}
}

fn test_through_relationships_reach_models_through_another() {
	for b in blogs() {
		ctx := b.ctx
		users := query[User]().with(['article_comments', 'popular_article_comments', 'latest_comment']).with_count(['article_comments']).order_by('id').get(ctx)!
		assert users.map(bodies(it.article_comments)) == [['Nice', 'Spam', 'Thanks'], ['Welcome'],
			[]string{}]
		assert users.map(it.article_comments_count) == [3, 1, 0]
		assert users.map(bodies(it.popular_article_comments).len) == [0, 0, 0]
		mut latest := []string{}
		for user in users {
			if comment := user.latest_comment {
				latest << comment.body
			} else {
				latest << ''
			}
		}
		assert latest == ['Thanks', 'Welcome', '']

		assert user_names(where_has(query[User](), 'article_comments', unapproved), ctx) == ['Taylor']
		// The query joins the table in between, so it may filter by its
		// columns.
		on_guest := related[Comment, User](b.abigail, 'article_comments').where('modeltest_articles.title', '=', 'Guest').get(ctx)!
		assert on_guest.map(it.body) == ['Welcome']
	}
}

fn test_relationship_aggregates_fill_their_fields() {
	for b in blogs() {
		ctx := b.ctx
		users := query[User]().with_sum('articles', 'votes').with_avg('articles', 'votes').with_min('articles', 'votes').with_max('articles', 'title').with_sum('popular_articles', 'votes').with_exists(['articles', 'profile']).order_by('id').get(ctx)!
		assert users.map(it.articles_votes) == [i64(60), 5, 0]
		assert users.map(it.popular_articles_vote) == [i64(50), 0, 0]
		assert users.map(it.articles_avg_votes or { -1.0 }) == [30.0, 5.0, -1.0]
		assert users.map(it.articles_min_votes or { -1 }) == [i64(10), 5, -1]
		assert users.map(it.articles_max_title) == ['Second', 'Guest', '']
		assert users.map(it.has_articles) == [true, true, false]
		assert users[0].has_profile or { false }
		assert users[1].has_profile != none && !(users[1].has_profile or { true })
		assert users[2].has_profile != none && !(users[2].has_profile or { true })

		// A join row's column aggregates too.
		db.table('article_tag').where('tag_id', '=', b.rust.id).update(ctx, {
			'pinned': true
		})!
		articles := query[Article]().with_exists(['pinned_tags']).order_by('id').get(ctx)!
		assert articles[0].has_pinned or { false }
		assert articles[2].has_pinned != none && !(articles[2].has_pinned or { true })
	}
}

fn approved(q Builder[Comment]) Builder[Comment] {
	return q.where('approved', '=', true)
}

fn test_with_count_counts_related_models() {
	for b in blogs() {
		ctx := b.ctx
		articles := with_count_query(query[Article](), 'comments', approved).order_by('id').get(ctx)!
		assert articles.map(it.comments_count or { -1 }) == [2, 0, 1]
		// A count doesn't load the models it counts.
		assert articles[0].comments == none

		users := query[User]().with_count(['articles']).order_by('id').get(ctx)!
		assert users.map(it.articles_count) == [2, 1, 0]
		assert failure(fn [ctx] () ! {
			query[Article]().with_count(['tags']).get(ctx)!
		}) == "model: Article's tags has no count field: add `tags_count ?int @[laravel.model.WithCount]`"
		assert failure(fn [ctx] () ! {
			query[User]().with_sum('articles', 'title').get(ctx)!
		}) == "model: User has no field for the sum of its articles: add a field marked @[laravel.model.WithSum(of: 'articles.title')]"
	}
}

fn top_article(q Builder[Article]) Builder[Article] {
	return q.order_by_desc('votes').limit(1)
}

fn test_load_loads_into_models_you_have() {
	for b in blogs() {
		ctx := b.ctx
		mut hello := b.hello
		load(ctx, mut hello, ['comments.user', 'tags'])!
		comments := hello.comments or { []Comment{} }
		assert comments.len == 3 && comments[0].user != none
		assert tag_names(hello.tags) == ['go', 'rust']

		// load replaces what a field holds.
		hello.tags = [Tag{
			name: 'stale'
		}]
		load(ctx, mut hello, ['tags'])!
		assert tag_names(hello.tags) == ['go', 'rust']

		mut users := [b.taylor, b.abigail, b.nuno]
		load_many(ctx, mut users, ['profile', 'articles'])!
		assert users[0].profile != none && users[1].profile == none
		assert users.map(titles(it.articles).len) == [2, 1, 0]
		assert users[2].articles != none
		mut nobody := []User{}
		load_many(ctx, mut nobody, ['articles'])!

		// load_query and load_many_query apply the clauses, and the
		// limit, to each model's articles.
		mut taylors_top := b.taylor
		load_query(ctx, mut taylors_top, 'articles', top_article)!
		assert titles(taylors_top.articles) == ['Second']
		mut tops := [b.taylor, b.abigail, b.nuno]
		load_many_query(ctx, mut tops, 'articles', top_article)!
		assert tops.map(titles(it.articles)) == [['Second'], ['Guest'], []string{}]

		mut taylor := b.taylor
		load_count(ctx, mut taylor, ['articles', 'popular_articles'])!
		load_exists(ctx, mut taylor, ['articles', 'profile'])!
		load_sum(ctx, mut taylor, 'articles', 'votes')!
		load_avg(ctx, mut taylor, 'articles', 'votes')!
		load_min(ctx, mut taylor, 'articles', 'votes')!
		load_max(ctx, mut taylor, 'articles', 'title')!
		assert taylor.articles_count == 2 && taylor.popular_articles_count == 1
		assert taylor.has_articles && (taylor.has_profile or { false })
		assert taylor.articles_votes == 60 && (taylor.articles_avg_votes or { 0.0 }) == 30.0
		assert (taylor.articles_min_votes or { 0 }) == 10 && taylor.articles_max_title == 'Second'
		mut nuno := b.nuno
		load_sum(ctx, mut nuno, 'articles', 'votes')!
		assert nuno.articles_votes == 0
	}
}

// The Go port writes a null for an empty optional column, and V's json2
// leaves an empty optional field out, as it does a relationship that
// isn't loaded.
fn test_unloaded_relationships_are_left_out_of_json() {
	for b in blogs() {
		ctx := b.ctx
		plain := query[Article]().where('title', '=', 'Second').first(ctx)!
		assert json2.encode(plain) == '{"id":${plain.id},"user_id":${plain.user_id},"author_email":"abigail@laravel.com","title":"Second","votes":50}'

		loaded := query[Article]().with(['comments', 'tags']).with_count(['comments']).with_exists(['pinned_tags']).where('title', '=', 'Second').first(ctx)!
		assert json2.encode(loaded).ends_with('"votes":50,"comments":[],"comments_count":0,"tags":[],"has_pinned":false}'), json2.encode(loaded)
	}
}

fn test_select_makes_a_model_query_a_subquery() {
	for b in blogs() {
		ctx := b.ctx
		voted := query[Article]().where('votes', '>', 20).select(['user_id'])
		users := query[User]().where_in_sub('id', voted).get(ctx)!
		assert users.map(it.name) == ['Taylor']
		authors := query[Article]().select(['user_id'])
		names := db.table('modeltest_users').where_not_in_sub('id', authors).pluck[string](ctx, 'name')!
		assert names == ['Nuno']
	}
}

fn test_chunk_reads_pages_in_the_querys_order() {
	for b in blogs() {
		ctx := b.ctx
		mut pages := [][]string{}
		mut loaded := []int{}
		mut reader := query[Article]().with(['comments']).order_by_desc('user_id').chunk(ctx, 2)
		for {
			articles := reader.next()!
			if articles.len == 0 {
				break
			}
			pages << articles.map(it.title)
			for article in articles {
				loaded << (article.comments or { []Comment{} }).len
			}
		}
		assert pages == [['Guest', 'Hello'], ['Second']]
		assert loaded == [1, 3, 0]

		pages = [][]string{}
		mut whole := query[Article]().chunk(ctx, 3)
		for {
			articles := whole.next()!
			if articles.len == 0 {
				break
			}
			pages << articles.map(it.title)
		}
		assert pages.len == 1 && pages[0].len == 3

		pages = [][]string{}
		mut limited := query[Article]().latest('id').offset(1).limit(2).chunk(ctx, 1)
		for {
			articles := limited.next()!
			if articles.len == 0 {
				break
			}
			pages << articles.map(it.title)
		}
		assert pages == [['Second'], ['Hello']]
	}
}

fn test_replicate_leaves_out_relationships_and_counts() {
	for b in blogs() {
		ctx := b.ctx
		hello := query[Article]().with(['user', 'comments']).with_count(['comments']).where('title', '=', 'Hello').first(ctx)!
		copied := replicate(hello)
		assert copied.user == none && copied.comments == none && copied.comments_count == none
		assert copied.user_id == hello.user_id && copied.id == 0
		assert hello.user != none && bodies(hello.comments).len == 3
	}
}

fn test_related_queries_one_models_related_models() {
	for b in blogs() {
		ctx := b.ctx
		assert related[Comment, Article](b.hello, 'comments').where('approved', '=', true).count(ctx)! == 2
		newest := related[Comment, Article](b.hello, 'comments').with(['user']).latest('id').get(ctx)!
		assert newest.len == 3 && newest[0].body == 'Thanks' && name_of_user(newest[0].user) == 'Taylor'

		tags := related[Tag, Article](b.hello, 'tags').order_by_desc('name').to_query().pluck[string](ctx, 'name')!
		assert tags == ['rust', 'go']
		author := related[User, Article](b.guest, 'user').first(ctx)!
		assert author.name == 'Abigail'
		// A null editor_id has no editor, and Abigail no profile.
		second := b.second
		abigail := b.abigail
		assert failure(fn [ctx, second] () ! {
			related[User, Article](second, 'editor').first(ctx)!
		}).starts_with('No query results')
		assert failure(fn [ctx, abigail] () ! {
			related[Profile, User](abigail, 'profile').first(ctx)!
		}).starts_with('No query results')
	}
}

struct NullableAuthor {
pub mut:
	id     i64
	handle ?string
	notes  ?[]NullableNote @[laravel.model.HasMany(foreign_key: 'author_handle', local_key: 'handle')]
}

fn (a NullableAuthor) table_name() string {
	return 'modeltest_nullable_authors'
}

struct NullableNote {
pub mut:
	id            i64
	author_handle ?string
	body          string
	author        ?&NullableAuthor @[laravel.model.BelongsTo(foreign_key: 'author_handle', owner_key: 'handle')]
}

fn (n NullableNote) table_name() string {
	return 'modeltest_nullable_notes'
}

fn test_related_and_where_belongs_to_never_match_null_keys() {
	for ctx in connections() {
		schema.drop_if_exists(ctx, 'modeltest_nullable_notes')!
		schema.drop_if_exists(ctx, 'modeltest_nullable_authors')!
		schema.create(ctx, 'modeltest_nullable_authors', fn (mut table schema.Blueprint) {
			table.id()
			table.string('handle').nullable()
		})!
		schema.create(ctx, 'modeltest_nullable_notes', fn (mut table schema.Blueprint) {
			table.id()
			table.string('author_handle').nullable()
			table.string('body')
		})!
		mut anonymous := NullableAuthor{}
		mut taylor := NullableAuthor{
			handle: 'taylor'
		}
		mut orphan := NullableNote{
			body: 'Orphan'
		}
		mut signed := NullableNote{
			author_handle: 'taylor'
			body:          'Signed'
		}
		create(ctx, mut anonymous)!
		create(ctx, mut taylor)!
		create(ctx, mut orphan)!
		create(ctx, mut signed)!

		assert related[NullableNote, NullableAuthor](anonymous, 'notes').get(ctx)!.len == 0
		assert related[NullableNote, NullableAuthor](anonymous, 'notes').delete(ctx)! == 0
		assert failure(fn [ctx, orphan] () ! {
			related[NullableAuthor, NullableNote](orphan, 'author').first(ctx)!
		}).starts_with('No query results')
		assert where_belongs_to(query[NullableNote](), 'author', anonymous).get(ctx)!.len == 0

		taylors := related[NullableNote, NullableAuthor](taylor, 'notes').get(ctx)!
		assert taylors.map(it.body) == ['Signed']
		assert related[NullableAuthor, NullableNote](signed, 'author').first(ctx)!.id == taylor.id
		by_taylor := where_belongs_to(query[NullableNote](), 'author', taylor).get(ctx)!
		assert by_taylor.map(it.body) == ['Signed']
		assert query[NullableNote]().count(ctx)! == 2

		assert failure(fn [ctx, signed] () ! {
			where_belongs_to(query[NullableNote](), 'author', signed).get(ctx)!
		}) == "model: NullableNote's author refers to a NullableAuthor, not a NullableNote"
		assert failure(fn [ctx, signed] () ! {
			where_belongs_to(query[NullableAuthor](), 'notes', signed).get(ctx)!
		}) == "model: where_belongs_to keeps models by a BelongsTo or MorphTo relationship, but NullableAuthor's notes is HasMany: query the related models with model.related"
		schema.drop_if_exists(ctx, 'modeltest_nullable_notes')!
		schema.drop_if_exists(ctx, 'modeltest_nullable_authors')!
	}
}

fn tags_of(ctx context.Context, article Article, relation string) []string {
	return related[Tag, Article](article, relation).order_by('name').to_query().pluck[string](ctx, 'name') or {
		panic(err)
	}
}

fn test_attach_detach_and_sync_write_join_rows() {
	for b in blogs() {
		ctx := b.ctx
		attach(ctx, b.second, 'tags', [b.golang.id, b.php.id])!
		assert tags_of(ctx, b.second, 'tags') == ['go', 'php']

		// rust wasn't attached.
		assert detach(ctx, b.second, 'tags', [b.php.id, b.rust.id])! == 1
		assert tags_of(ctx, b.second, 'tags') == ['go']

		mut changes := sync(ctx, b.hello, 'tags', [b.rust.id, b.php.id, b.php.id])!
		assert changes.attached == [b.php.id] && changes.detached == [b.golang.id]
		assert changes.updated.len == 0
		assert tags_of(ctx, b.hello, 'tags') == ['php', 'rust']
		// sync didn't touch another article's join rows.
		assert tags_of(ctx, b.guest, 'tags') == ['go']

		changes = sync(ctx, b.hello, 'labels', []i64{})!
		assert changes.attached.len == 0 && changes.detached == [b.php.id]
		assert tags_of(ctx, b.hello, 'labels') == []
		attach(ctx, b.hello, 'labels', [b.golang.id])!
		assert tags_of(ctx, b.hello, 'labels') == ['go']

		// toggle detaches the linked keys it's given, and attaches the
		// others.
		changes = toggle(ctx, b.guest, 'tags', [b.golang.id, b.rust.id, b.rust.id])!
		assert changes.attached == [b.rust.id] && changes.detached == [b.golang.id]
		assert changes.updated.len == 0
		assert tags_of(ctx, b.guest, 'tags') == ['rust']

		golang := b.golang.id
		assert failure(fn [ctx, golang] () ! {
			attach(ctx, Article{
				title: 'Unsaved'
			}, 'tags', [golang])!
		}).contains('model.create')
		hello := b.hello
		assert failure(fn [ctx, hello, golang] () ! {
			attach(ctx, hello, 'comments', [golang])!
		}) == "model: attach writes a join table, but Article's comments is a HasMany relationship, not BelongsToMany, MorphToMany, or MorphedByMany"

		// A scoped relationship's writes change only the join rows it
		// holds.
		db.table('article_tag').where('tag_id', '=', b.rust.id).update(ctx, {
			'pinned': true
		})!
		assert detach(ctx, b.hello, 'pinned_tags', [b.php.id])! == 0
		pinned := sync(ctx, b.hello, 'pinned_tags', []i64{})!
		assert pinned.detached == [b.rust.id]
		assert tags_of(ctx, b.hello, 'tags') == ['php']
	}
}

struct JoinRow {
	tag_id i64
	pinned bool
	note   ?string
}

fn join_rows(ctx context.Context, article Article) []string {
	rows := db.table('article_tag').select('tag_id', 'pinned', 'note').where('article_id', '=', article.id).order_by('tag_id').get[JoinRow](ctx) or {
		panic(err)
	}
	return rows.map('${it.tag_id} ${it.pinned} ${it.note or { '-' }}')
}

fn test_join_row_writes_set_their_columns() {
	for b in blogs() {
		ctx := b.ctx
		golang := b.golang.id
		rust := b.rust.id
		php := b.php.id
		// The rows have different columns, so they can't share a statement.
		attach_with(ctx, b.second, 'tags', {
			golang: db.Values({
				'pinned': db.Value(true)
			})
			php:    db.Values({
				'note': db.Value('Legacy')
			})
		})!
		assert join_rows(ctx, b.second) == ['${golang} true -', '${php} false Legacy']

		update_join_row(ctx, b.second, 'tags', php, {
			'pinned': db.Value(true)
		})!
		assert join_rows(ctx, b.second) == ['${golang} true -', '${php} true Legacy']

		// sync_with detaches go, keeps php with new values, and attaches
		// rust with its own.
		changes := sync_with(ctx, b.second, 'tags', {
			php:  db.Values({
				'pinned': db.Value(false)
				'note':   'Kept'
			})
			rust: db.Values({
				'pinned': db.Value(true)
			})
		})!
		assert changes.attached == [rust] && changes.detached == [golang] && changes.updated == [php]
		assert join_rows(ctx, b.second) == ['${rust} true -', '${php} false Kept']
		// Another article's join rows keep their values.
		assert join_rows(ctx, b.guest) == ['${golang} false -']
	}
}

// Counter counts the statements a connection runs.
@[heap]
struct Counter {
mut:
	queries int
}

// counted returns a SQLite context whose statements the counter counts,
// with the blog's rows.
fn counted(mut counter Counter) !Blog {
	database := db.open(
		drivers:     [sqlite.driver]
		connections: {
			'default': db.Connection{
				url:      'sqlite::memory:'
				listener: fn [mut counter] (_ context.Context, _ db.ExecutedQuery) {
					counter.queries++
				}
			}
		}
	)!
	mut bg := context.background()
	return fill_blog(db.with_database(bg, database))
}

fn test_eager_loading_runs_one_query_per_relationship() {
	mut counter := &Counter{}
	b := counted(mut counter)!
	counter.queries = 0
	articles := query[Article]().with(['user', 'comments.user', 'tags']).with_count(['comments']).get(b.ctx)!
	assert articles.len == 3
	// The articles, their users, their comments, the comments' users,
	// their tags, and their comment counts.
	assert counter.queries == 6
}

fn test_load_missing_loads_only_what_models_dont_hold() {
	mut counter := &Counter{}
	b := counted(mut counter)!
	ctx := b.ctx

	mut articles := [b.hello, b.second, b.guest]
	articles[0].user = &User{
		name: 'Held'
	}
	counter.queries = 0
	load_many_missing(ctx, mut articles, ['user'])!
	assert articles.map(name_of_user(it.user)) == ['Held', 'Taylor', 'Abigail']
	assert counter.queries == 1

	counter.queries = 0
	load_many_missing(ctx, mut articles, ['user'])!
	assert counter.queries == 0

	// A nested load loads the comments of every article, including the
	// article that Taylor already held.
	mut users := [b.taylor, b.abigail]
	users[0].articles = [b.hello]
	counter.queries = 0
	load_many_missing(ctx, mut users, ['articles.comments'])!
	taylors := users[0].articles or { []Article{} }
	abigails := users[1].articles or { []Article{} }
	assert taylors.len == 1 && bodies(taylors[0].comments).len == 3
	assert abigails.len == 1 && bodies(abigails[0].comments) == ['Welcome']
	assert counter.queries == 2

	mut hello := b.hello
	hello.tags = [Tag{
		name: 'held'
	}]
	load_missing(ctx, mut hello, ['tags', 'user'])!
	assert tag_names(hello.tags) == ['held'] && name_of_user(hello.user) == 'Taylor'

	// A nested single model gets its relationship too.
	mut comments := query[Comment]().with(['user']).where('body', '=', 'Nice').get(ctx)!
	load_many_missing(ctx, mut comments, ['user.profile', 'user.articles'])!
	user := comments[0].user or { &User{} }
	assert user.name == 'Abigail' && user.profile == none && titles(user.articles) == ['Guest']
}

// tagging is a tag as a join-row model reads it, without the
// relationships it loads.
fn tagging(tag Tag, join Tagging) string {
	return '${tag.id} ${tag.name} ${join.pinned} ${join.note or { '-' }}'
}

fn shown_taggings(taggings ?[]ArticleTag) []string {
	mut out := (taggings or { []ArticleTag{} }).map(tagging(it.Tag, it.join))
	out.sort()
	return out
}

fn rust_pinned(q Builder[ArticleTag]) Builder[ArticleTag] {
	return q.where('article_tag.pinned', '=', true)
}

fn pinned_tag(q Builder[Tag]) Builder[Tag] {
	return q.where('article_tag.pinned', '=', true)
}

fn test_join_rows_load_with_their_related_models() {
	for b in blogs() {
		ctx := b.ctx
		update_join_row(ctx, b.hello, 'tags', b.rust.id, {
			'pinned': db.Value(true)
			'note':   'Fast'
		})!
		golang := tagging(b.golang, Tagging{})
		rust := tagging(b.rust, Tagging{
			pinned: true
			note:   'Fast'
		})

		articles := query[Article]().with(['taggings.articles']).order_by('id').get(ctx)!
		hello := articles[0]
		second := articles[1]
		assert shown_taggings(hello.taggings) == [golang, rust]
		assert second.taggings != none && shown_taggings(second.taggings) == []
		// The tags' own relationships load into each element.
		for one in hello.taggings or { []ArticleTag{} } {
			if one.name == 'go' {
				assert titles(one.articles) == ['Guest', 'Hello']
			}
		}

		pinned := with_query(query[Article](), 'taggings', rust_pinned).find(ctx, b.hello.id)!
		assert shown_taggings(pinned.taggings) == [rust]

		// related reads join rows through any BelongsToMany relationship,
		// including one whose field holds plain tags.
		for relation in ['taggings', 'tags'] {
			got := related[ArticleTag, Article](b.hello, relation).order_by_desc('article_tag.pinned').get(ctx)!
			assert got.map(tagging(it.Tag, it.join)) == [rust, golang], relation
		}
		found := related[ArticleTag, Article](b.hello, 'tags').find(ctx, b.rust.id)!
		assert tagging(found.Tag, found.join) == rust
		second_article := b.second
		assert failure(fn [ctx, second_article] () ! {
			related[ArticleTag, Article](second_article, 'tags').first(ctx)!
		}).starts_with('No query results')
		mut chunks := [][]string{}
		mut pages := related[ArticleTag, Article](b.hello, 'tags').chunk_by_id(ctx, 1)
		for {
			page := pages.next()!
			if page.len == 0 {
				break
			}
			chunks << page.map(tagging(it.Tag, it.join))
		}
		assert chunks == [[golang], [rust]]

		paged := related[ArticleTag, Article](b.hello, 'tags').order_by('name').paginate(ctx, pagination.Page{
			number: 2
			size:   1
		})!
		assert paged.total() == 2 && paged.items().map(tagging(it.Tag, it.join)) == [rust]

		// A plain query of the related models filters and orders by the
		// join table's columns too.
		order := related[Tag, Article](b.hello, 'tags').order_by_desc('article_tag.pinned').to_query().pluck[string](ctx, 'name')!
		assert order == ['rust', 'go']
		with_pinned := where_has(query[Article](), 'tags', pinned_tag).to_query().pluck[string](ctx, 'title')!
		assert with_pinned == ['Hello']

		encoded := json2.encode(ArticleTag{
			Tag:  Tag{
				id:   b.rust.id
				name: 'rust'
			}
			join: Tagging{
				pinned: true
				note:   'Fast'
			}
		})
		// The embedded tag's fields are the tagging's own, as in the Go port.
		assert encoded == '{"id":${b.rust.id},"name":"rust","join":{"pinned":true,"note":"Fast"}}'
	}
}

fn test_join_row_timestamps_are_set_when_the_join_row_declares_them() {
	for b in blogs() {
		ctx := b.ctx
		start := time.unix(time.utc().unix())
		is_now := fn [start] (at ?time.Time) bool {
			t := at or { return false }
			return t.unix() >= start.unix() && t.unix() < time.utc().unix() + 2
		}
		past := time.new(year: 2020, month: 1, day: 2, hour: 3, minute: 4, second: 5)
		stamps_of := fn [ctx] (article Article, tag i64) Stamps {
			return db.table('article_tag').select('created_at', 'updated_at').where('article_id', '=', article.id).where('tag_id', '=', tag).first[OptionalStamps](ctx) or {
				panic(err)
			}.stamps()
		}

		// A relationship whose field holds plain tags declares no timestamps.
		attach(ctx, b.second, 'tags', [b.golang.id])!
		mut got := db.table('article_tag').select('created_at', 'updated_at').where('article_id', '=', b.second.id).where('tag_id', '=', b.golang.id).first[OptionalStamps](ctx)!
		assert got.created_at == none && got.updated_at == none

		attach(ctx, b.second, 'stamped', [b.rust.id])!
		mut stamps := stamps_of(b.second, b.rust.id)
		assert is_now(stamps.created_at) && is_now(stamps.updated_at)

		// A value the write is given wins over the current time.
		attach_with(ctx, b.second, 'stamped', {
			b.php.id: db.Values({
				'created_at': db.Value(past)
				'updated_at': past
			})
		})!
		stamps = stamps_of(b.second, b.php.id)
		assert stamps.created_at.unix() == past.unix() && (stamps.updated_at or { time.Time{} }).unix() == past.unix()

		update_join_row(ctx, b.second, 'stamped', b.php.id, {
			'pinned': db.Value(true)
		})!
		stamps = stamps_of(b.second, b.php.id)
		assert stamps.created_at.unix() == past.unix() && is_now(stamps.updated_at)

		// sync_with stamps the row it keeps and changes, and the row it
		// inserts.
		sync_with(ctx, b.hello, 'stamped', {
			b.golang.id: db.Values({
				'note': db.Value('Kept')
			})
			b.php.id:    db.Values{}
		})!
		got = db.table('article_tag').select('created_at', 'updated_at').where('article_id', '=', b.hello.id).where('tag_id', '=', b.golang.id).first[OptionalStamps](ctx)!
		assert got.created_at == none && is_now(got.updated_at)
		stamps = stamps_of(b.hello, b.php.id)
		assert is_now(stamps.created_at) && is_now(stamps.updated_at)

		toggle(ctx, b.guest, 'stamped', [b.rust.id])!
		stamps = stamps_of(b.guest, b.rust.id)
		assert is_now(stamps.created_at) && is_now(stamps.updated_at)

		found := related[StampedTag, Article](b.guest, 'stamped').find(ctx, b.rust.id)!
		assert is_now(found.join.created_at) && is_now(found.join.updated_at)
	}
}

struct OptionalStamps {
	created_at ?time.Time
	updated_at ?time.Time
}

fn (o OptionalStamps) stamps() Stamps {
	return Stamps{
		created_at: o.created_at or { time.Time{} }
		updated_at: o.updated_at
	}
}

@[heap]
struct RelatedHeard {
mut:
	lines []string
}

fn test_create_related_sets_the_keys_that_link_the_models() {
	for b in blogs() {
		heard := &RelatedHeard{}
		ctx := event.with_dispatcher(b.ctx, event.new([
			event.listen(fn [heard] (_ context.Context, e Created[Comment]) ! {
				mut h := unsafe { heard }
				h.lines << 'comment ${e.model.body}'
			}),
			event.listen(fn [heard] (_ context.Context, e Created[Tag]) ! {
				mut h := unsafe { heard }
				h.lines << 'tag ${e.model.name}'
			}),
		]))
		mut comment := Comment{
			user_id: b.nuno.id
			body:    'First!'
		}
		create_related(ctx, b.second, 'comments', mut comment)!
		assert comment.id != 0 && comment.article_id == b.second.id

		mut profile := Profile{
			bio: 'Pest'
		}
		create_related(ctx, b.nuno, 'profile', mut profile)!
		assert profile.user_id == b.nuno.id

		// authored matches author_email with the user's email, not an id.
		mut authored := Article{
			user_id: b.taylor.id
			title:   'By email'
		}
		create_related(ctx, b.nuno, 'authored', mut authored)!
		assert authored.author_email == b.nuno.email

		mut laravel := Tag{
			name: 'laravel'
		}
		create_related(ctx, b.second, 'tags', mut laravel)!
		assert laravel.id != 0
		assert tags_of(ctx, b.second, 'tags') == ['laravel']
		mut label := Tag{
			name: 'label'
		}
		create_related(ctx, b.second, 'labels', mut label)!
		label_ids := db.table('modeltest_labels').where('post_id', '=', b.second.id).pluck[i64](ctx, 'label_id')!
		assert label_ids == [label.id]

		mut comments := [Comment{
			user_id: b.taylor.id
			body:    'One'
		}, Comment{
			user_id: b.nuno.id
			body:    'Two'
		}]
		create_many_related(ctx, b.guest, 'comments', mut comments)!
		assert comments[0].article_id == b.guest.id && comments[1].article_id == b.guest.id
		assert comments[1].id != 0
		assert heard.lines == ['comment First!', 'tag laravel', 'tag label', 'comment One',
			'comment Two'], 'the Created events: ${heard.lines}'

		// When the join row can't be inserted, the tag rolls back with it,
		// and its event is dropped.
		mut cleared := unsafe { heard }
		cleared.lines = []
		db.exec(ctx, 'drop table modeltest_labels')!
		mut lost := Tag{
			name: 'lost'
		}
		hello := b.hello
		assert failure(fn [ctx, hello, mut lost] () ! {
			create_related(ctx, hello, 'labels', mut lost)!
		}) != ''
		assert !query[Tag]().where('name', '=', 'lost').exists(ctx)!
		assert heard.lines.len == 0, 'a failed join row heard ${heard.lines}'

		assert failure(fn [ctx] () ! {
			mut empty := Comment{}
			create_related(ctx, Article{}, 'comments', mut empty)!
		}).contains('model.create')
	}
}

fn test_associate_sets_the_foreign_key_and_the_parent() {
	for b in blogs() {
		ctx := b.ctx
		mut comment := Comment{
			article_id: b.hello.id
			body:       'Moved'
		}
		assert associated(comment, 'user')! == false
		associate(mut comment, 'user', b.abigail)!
		assert comment.user_id == b.abigail.id && name_of_user(comment.user) == 'Abigail'
		assert associated(comment, 'user')!
		create(ctx, mut comment)!
		assert query[Comment]().where('body', '=', 'Moved').first(ctx)!.user_id == b.abigail.id

		// A user without an id leaves the key empty.
		associate(mut comment, 'user', User{})!
		assert comment.user_id == 0 && !associated(comment, 'user')!

		// author is matched by email.
		mut article := Article{}
		associate(mut article, 'author', b.nuno)!
		assert article.author_email == b.nuno.email

		mut note := Comment{}
		relate(b.second, 'comments', mut note)!
		assert note.article_id == b.second.id
	}
}

fn test_relationship_mistakes_are_errors_with_the_fix() {
	ctx := connections()[0]
	article := Article{
		id: 1
	}
	cases := {
		'unknown':                                     fn [ctx] () ! {
			query[Article]().with(['coments']).get(ctx)!
		}
		'unknown nested':                              fn [ctx] () ! {
			query[Article]().with(['comments.author']).get(ctx)!
		}
		'none':                                        fn [ctx] () ! {
			query[Profile]().has('comments').get(ctx)!
		}
		'no count field':                              fn [ctx] () ! {
			query[Article]().with_count(['tags']).get(ctx)!
		}
		'wrong builder':                               fn [ctx] () ! {
			with_query(query[Article](), 'comments', rusty).get(ctx)!
		}
		'attach to has many':                          fn [ctx, article] () ! {
			attach(ctx, article, 'comments', [1])!
		}
		'join row in a model query':                   fn [ctx] () ! {
			query[ArticleTag]().get(ctx)!
		}
		'join row in a write':                         fn [ctx] () ! {
			mut joined := ArticleTag{}
			create(ctx, mut joined)!
		}
		'join row through has many':                   fn [ctx] () ! {
			query[JoinedComments]().get(ctx)!
		}
		'join row through a relationship without one': fn [ctx] () ! {
			related[ArticleTag, User](User{
				id: 1
			}, 'articles').get(ctx)!
		}
		'create through belongs to':                   fn [ctx, article] () ! {
			mut user := User{}
			create_related(ctx, article, 'user', mut user)!
		}
		'create the wrong model':                      fn [ctx, article] () ! {
			mut tag := Tag{}
			create_related(ctx, article, 'comments', mut tag)!
		}
		'create through a through relationship':       fn [ctx] () ! {
			mut comment := Comment{}
			create_related(ctx, User{
				id: 1
			}, 'article_comments', mut comment)!
		}
		'missing scope':                               fn [ctx] () ! {
			query[ScopeMissing]().has('posts').get(ctx)!
		}
		'of_many':                                     fn [ctx] () ! {
			query[OfManyBroken]().get(ctx)!
		}
		'through a belongs_to':                        fn [ctx] () ! {
			query[ThroughBroken]().has('authors').get(ctx)!
		}
		'no aggregate field':                          fn [ctx] () ! {
			query[Article]().with_sum('comments', 'id').get(ctx)!
		}
		'aggregate field type':                        fn [ctx] () ! {
			query[AvgBroken]().get(ctx)!
		}
		'count operator':                              fn [ctx] () ! {
			query[User]().has_count('articles', 'like', 2).get(ctx)!
		}
		'wrong field type':                            fn [ctx] () ! {
			query[Broken]().get(ctx)!
		}
	}
	wants := {
		'unknown':                                     'model: Article has no relationship "coments": its relationships are user, editor, author, comments, tags, labels, taggings, stamped, pinned_tags'
		'unknown nested':                              'model: Comment has no relationship "author": its relationships are user'
		'none':                                        'model: Profile has no relationship "comments": it has none, so mark a field such as `comments ?[]Comment @[laravel.model.HasMany]`'
		'no count field':                              "model: Article's tags has no count field: add `tags_count ?int @[laravel.model.WithCount]`"
		'wrong builder':                               "model: Article's comments are Comment models, but with_query was given a function of a model.Builder[Tag]"
		'attach to has many':                          "model: attach writes a join table, but Article's comments is a HasMany relationship, not BelongsToMany, MorphToMany, or MorphedByMany"
		'join row in a model query':                   "model: ArticleTag holds a Tag with its join row, so it's read through the relationship that joins them, with model.related[ArticleTag, ...] or with"
		'join row in a write':                         'model: create takes a model, but ArticleTag holds a Tag with its join row: pass the Tag it embeds, such as x.Tag'
		'join row through has many':                   'model: JoinedComments.taggings is a HasMany relationship, but ArticleTag holds a join row, which only a BelongsToMany relationship has'
		'join row through a relationship without one': "model: User's articles are Article models, but related was given a function of a model.Builder[ArticleTag]"
		'create through belongs to':                   "model: create_related creates a model whose row refers to the Article, but Article's user is the Article's foreign key: create the User with model.create, then set the key"
		'create the wrong model':                      "model: Article's comments are Comment models, but create_related was given a Tag"
		'create through a through relationship':       "model: create_related writes through User's article_comments, but a through relationship only reads: write through Article's comments relationship instead"
		'missing scope':                               "model: ScopeMissing.posts's attribute has the option scope: featured, so Article has the method `fn (m Article) scope(name string, q model.Builder[Article]) ?model.Builder[Article]` that returns the query for 'featured'"
		'of_many':                                     "model: OfManyBroken.latest's attribute has the option of_many: newest, but of_many is latest, oldest, max:column, or min:column"
		'through a belongs_to':                        "model: ThroughBroken.authors reaches its models through Article's user, which is a BelongsTo relationship, but a through relationship reaches them through HasOne, HasMany, MorphOne, or MorphMany relationships without of_many"
		'no aggregate field':                          "model: Article has no field for the sum of its comments: add a field marked @[laravel.model.WithSum(of: 'comments.id')]"
		'aggregate field type':                        "model: AvgBroken.average is marked @[laravel.model.WithAvg(of: 'articles.votes')], so it's a float or an optional one"
		'count operator':                              'model: a count compares with =, <>, <, <=, >, or >=, not "like"'
		'wrong field type':                            "model: Broken.owner is a BelongsTo relationship, so it's an optional reference to a model, such as ?&User"
	}
	for name, use in cases {
		assert failure(use) == wants[name], name
	}
}

// Broken has a relationship field of the wrong type.
struct Broken {
	id    i64
	owner User @[laravel.model.BelongsTo]
}

// ScopeMissing names a scope that Article doesn't have. (Profile has no
// scope method at all, so the Go port's Post becomes Article here.)
struct ScopeMissing {
	id    i64
	posts ?[]Article @[laravel.model.HasMany(scope: 'featured')]
}

struct OfManyBroken {
	id     i64
	latest ?&Article @[laravel.model.HasOne(of_many: 'newest')]
}

struct ThroughBroken {
	id       i64
	articles ?[]Article @[laravel.model.HasMany]
	authors  ?[]User    @[laravel.model.HasManyThrough(through: 'articles.user')]
}

struct AvgBroken {
	id       i64
	articles ?[]Article @[laravel.model.HasMany]
	average  string     @[laravel.model.WithAvg(of: 'articles.votes')]
}

struct Section {
pub mut:
	id        i64
	parent_id ?i64
	name      string

	parent   ?&Section  @[laravel.model.BelongsTo(foreign_key: 'parent_id')]
	children ?[]Section @[laravel.model.HasMany(foreign_key: 'parent_id')]
}

fn (s Section) table_name() string {
	return 'modeltest_sections'
}

// sections creates the sections table and fills it: Books and Music are
// at the top, Jazz and Rock in Music, Poetry in Books, and with bebop,
// Bebop in Jazz.
fn sections(ctx context.Context, bebop bool) ! {
	db.exec(ctx, 'drop table if exists modeltest_sections')!
	db.exec(ctx, 'create table modeltest_sections (id bigint primary key, parent_id bigint null, name varchar(255) not null)')!
	mut all := [Section{
		id:   1
		name: 'Books'
	}, Section{
		id:   2
		name: 'Music'
	}, Section{
		id:        3
		parent_id: 2
		name:      'Jazz'
	}, Section{
		id:        4
		parent_id: 2
		name:      'Rock'
	}, Section{
		id:        5
		parent_id: 1
		name:      'Poetry'
	}]
	if bebop {
		all << Section{
			id:        6
			parent_id: 3
			name:      'Bebop'
		}
	}
	for mut one in all {
		create(ctx, mut one)!
	}
}

fn section_names(q Builder[Section], ctx context.Context) []string {
	found := q.order_by('name').get(ctx) or { panic(err) }
	return found.map(it.name)
}

fn in_query_order(q Builder[User], ctx context.Context) []string {
	found := q.get(ctx) or { panic(err) }
	return found.map(it.name)
}

fn test_order_by_sorts_by_a_subquery_or_a_relationship_count() {
	for b in blogs() {
		ctx := b.ctx
		assert in_query_order(query[User]().order_by_count_desc('articles').order_by('name'), ctx) == ['Taylor', 'Abigail', 'Nuno']
		articles := query[Article]().order_by_count('tags').limit(2).get(ctx)!
		assert articles.map(it.title) == ['Second', 'Guest']
		// The scope counts only the popular articles.
		assert in_query_order(query[User]().order_by_count_desc('popular_articles').order_by_desc('name'), ctx) == ['Taylor', 'Nuno', 'Abigail']

		top_votes := db.table('modeltest_articles').select_raw('max(votes)').where_column('modeltest_articles.user_id', '=', 'modeltest_users.id')
		writers := query[User]().has('articles')
		assert in_query_order(writers.order_by_sub(top_votes), ctx) == ['Abigail', 'Taylor']
		assert in_query_order(writers.order_by_sub_desc(top_votes), ctx) == ['Taylor', 'Abigail']

		// A section's children are sections too, in the same table.
		sections(ctx, false)!
		found := query[Section]().order_by_count_desc('children').order_by('name').get(ctx)!
		assert found.map(it.name) == ['Music', 'Books', 'Jazz', 'Poetry', 'Rock']
	}
}

fn test_where_relation_filters_by_single_related_condition() {
	for b in blogs() {
		ctx := b.ctx
		users := query[User]()
		assert user_names(users.where_relation('articles', 'votes', '>', 20), ctx) == ['Taylor']
		assert user_names(users.where_relation_eq('articles', 'title', 'Guest'), ctx) == ['Abigail']
		assert user_names(users.where_relation_eq('articles.tags', 'name', 'rust'), ctx) == ['Taylor']
		assert user_names(users.where_eq('name', 'Nuno').or_where_relation('articles', 'votes', '>', 20), ctx) == ['Nuno', 'Taylor']
		assert user_names(users.where_eq('name', 'Nuno').or_where_relation_eq('articles', 'title', 'Guest'), ctx) == ['Abigail', 'Nuno']
		assert user_names(users.where_doesnt_have_relation('articles', 'votes', '>', 20), ctx) == ['Abigail', 'Nuno']
		assert user_names(users.where_doesnt_have_relation_eq('articles', 'title', 'Guest'), ctx) == ['Nuno', 'Taylor']
		assert user_names(users.where_eq('name', 'Taylor').or_where_doesnt_have_relation('articles', 'votes', '>', 20), ctx) == ['Abigail', 'Nuno', 'Taylor']
		assert user_names(users.where_eq('name', 'Abigail').or_where_doesnt_have_relation_eq('articles', 'title', 'Guest'), ctx) == ['Abigail', 'Nuno', 'Taylor']
		// The join table's columns don't make the related column ambiguous.
		assert article_titles(query[Article]().where_relation_eq('tags', 'name', 'rust'), ctx) == ['Hello']
	}
}

struct OrderedArticlesUser {
pub mut:
	id   i64
	name string

	recent_articles       ?[]Article @[laravel.model.HasMany(foreign_key: 'user_id', scope: 'recent')]
	recent_articles_count int        @[laravel.model.WithCount]
}

fn (o OrderedArticlesUser) table_name() string {
	return 'modeltest_users'
}

fn voted_latest(q Builder[Article]) Builder[Article] {
	return q.where('votes', '>', 0).latest('id')
}

fn distinct_articles(q Builder[Article]) Builder[Article] {
	return q.distinct()
}

fn test_grouped_relation_queries_ignore_order_by() {
	for b in blogs() {
		ctx := b.ctx
		counted := with_count_query(query[User](), 'articles', voted_latest).order_by('id').get(ctx)!
		assert counted.map('${it.name} ${it.articles_count}') == ['Taylor 2', 'Abigail 1', 'Nuno 0']

		assert user_names(where_has_count(query[User](), 'articles', '>=', 1, voted_latest), ctx) == ['Abigail', 'Taylor']
		none_recent := where_has_count(query[OrderedArticlesUser](), 'recent_articles', '=', 0, distinct_articles).order_by('name').get(ctx)!
		assert none_recent.map(it.name) == ['Nuno']

		ordered := query[OrderedArticlesUser]().order_by_count_desc('recent_articles').order_by('name').get(ctx)!
		assert ordered.map(it.name) == ['Taylor', 'Abigail', 'Nuno']
		with_recent := query[OrderedArticlesUser]().with_count(['recent_articles']).order_by('id').get(ctx)!
		assert with_recent.map(it.recent_articles_count) == [2, 1, 0]
	}
}

fn named(name string) fn (Builder[Section]) Builder[Section] {
	return fn [name] (q Builder[Section]) Builder[Section] {
		return q.where('name', '=', name)
	}
}

fn leaves(q Builder[Section]) Builder[Section] {
	return q.doesnt_have('children')
}

fn second_title(q Builder[Article]) Builder[Article] {
	return q.where('title', '=', 'Second')
}

fn pinned_only(q Builder[Tag]) Builder[Tag] {
	return q.where('article_tag.pinned', '=', true)
}

struct SectionCase {
	name   string
	query  Builder[Section]
	want   []string
	no_agg bool
}

fn test_doesnt_have_and_zero_has_count_handle_self_references_and_relations() {
	for b in blogs() {
		ctx := b.ctx
		sections(ctx, true)!
		cases := [
			SectionCase{"self doesn't have children", query[Section]().doesnt_have('children'), ['Bebop', 'Poetry', 'Rock'], true},
			SectionCase{"self doesn't have parent (null key)", query[Section]().doesnt_have('parent'), ['Books', 'Music'], true},
			SectionCase{"self where doesn't have child named Jazz", where_doesnt_have(query[Section](), 'children', named('Jazz')), ['Bebop', 'Books', 'Jazz', 'Poetry', 'Rock'], true},
			SectionCase{"nested self where doesn't have leaf child", where_doesnt_have(query[Section](), 'children', leaves), ['Bebop', 'Poetry', 'Rock'], true},
			SectionCase{'self has count = 0', query[Section]().has_count('children', '=', 0), ['Bebop', 'Poetry', 'Rock'], true},
			SectionCase{'self has count <= 0', query[Section]().has_count('children', '<=', 0), ['Bebop', 'Poetry', 'Rock'], true},
			SectionCase{'self has count < 1', query[Section]().has_count('children', '<', 1), ['Bebop', 'Poetry', 'Rock'], true},
			SectionCase{'self has count < 2', query[Section]().has_count('children', '<', 2), ['Bebop', 'Books', 'Jazz', 'Poetry', 'Rock'], false},
			SectionCase{'self has count <> 1', query[Section]().has_count('children', '<>', 1), ['Bebop', 'Music', 'Poetry', 'Rock'], false},
			SectionCase{'self has count >= 0', query[Section]().has_count('children', '>=', 0), ['Bebop', 'Books', 'Jazz', 'Music', 'Poetry', 'Rock'], false},
		]
		dialect := db.dialect_of(ctx)!
		for c in cases {
			assert section_names(c.query, ctx) == c.want, c.name
			if c.no_agg {
				statement, _ := c.query.to_sql(dialect)!
				lower := statement.to_lower()
				assert !lower.contains('group by') && !lower.contains('having'), '${c.name}: ${statement}'
			}
		}

		assert user_names(where_doesnt_have(query[User](), 'latest_article', second_title), ctx) == ['Abigail', 'Nuno']
		assert user_names(query[User]().doesnt_have('article_comments'), ctx) == ['Nuno']
		db.table('article_tag').where('article_id', '=', b.hello.id).where('tag_id', '=', b.rust.id).update(ctx, {
			'pinned': true
		})!
		assert article_titles(where_doesnt_have(query[Article](), 'tags', pinned_only), ctx) == ['Guest', 'Second']
	}
}

// question_marks writes a PostgreSQL statement's $1, $2 placeholders as
// the ? that a raw statement takes.
fn question_marks(statement string) string {
	mut out := []u8{}
	mut i := 0
	for i < statement.len {
		if statement[i] == `$` && i + 1 < statement.len && statement[i + 1].is_digit() {
			out << `?`
			i++
			for i < statement.len && statement[i].is_digit() {
				i++
			}
			continue
		}
		out << statement[i]
		i++
	}
	return out.bytestr()
}

fn popular_votes(q Builder[Article]) Builder[Article] {
	return q.where('votes', '>', 20)
}

struct PlanCase {
	name   string
	query  Builder[User]
	no_agg bool
}

fn test_doesnt_have_and_has_count_plan_anti_join_on_postgres() {
	for b in blogs() {
		ctx := b.ctx
		if db.dialect_of(ctx)! != .postgres {
			continue
		}
		db.exec(ctx, 'create index modeltest_articles_user_id_idx on modeltest_articles (user_id)')!
		db.exec(ctx, "insert into modeltest_users (name, email) select 'User ' || g, 'user' || g || '@example.com' from generate_series(1, 2000) g")!
		// 10,000 articles go to 4 of every 5 users, skipping multiples of
		// 5, so users without articles appear throughout the key order.
		db.exec(ctx, "insert into modeltest_articles (user_id, author_email, title, votes) select ((g - 1) % 1600) + 1 + (((g - 1) % 1600) / 4), 'user' || (((g - 1) % 1600) + 1 + (((g - 1) % 1600) / 4)) || '@example.com', 'Post ' || g, g % 50 from generate_series(1, 10000) g")!
		db.exec(ctx, 'analyze modeltest_users')!
		db.exec(ctx, 'analyze modeltest_articles')!

		db.transaction(ctx, fn (tx context.Context) ! {
			// A tight work_mem makes a not in subquery an unhashed SubPlan,
			// while not exists stays an Anti Join.
			db.exec(tx, "set local work_mem = '64kB'")!

			// A limit stops early instead of scanning every article,
			// for an ordered relationship's zero count too.
			page := query[User]().doesnt_have('articles').order_by('id').limit(15).get(tx)!
			assert page.len == 15 && page[0].id == 5 && page[14].id == 75
			ordered := query[OrderedArticlesUser]().has_count('recent_articles', '=', 0).order_by('id').limit(15).get(tx)!
			assert ordered.len == 15 && ordered[0].id == 5 && ordered[14].id == 75
			read := db.select[i64](tx, 'select seq_tup_read + idx_tup_fetch from pg_stat_xact_user_tables where relname = ?', 'modeltest_articles')!
			assert read.len == 1 && read[0] < 1000, 'read ${read} article rows'

			cases := [
				PlanCase{"doesn't have", query[User]().doesnt_have('articles'), true},
				PlanCase{"doesn't have, limit 15", query[User]().doesnt_have('articles').order_by('id').limit(15), true},
				PlanCase{"where doesn't have", where_doesnt_have(query[User](), 'articles', popular_votes), true},
				PlanCase{'has count = 0', query[User]().has_count('articles', '=', 0), true},
				PlanCase{'has count <= 0', query[User]().has_count('articles', '<=', 0), true},
				PlanCase{'has count < 1', query[User]().has_count('articles', '<', 1), true},
				PlanCase{'has count < 2', query[User]().has_count('articles', '<', 2), false},
			]
			for c in cases {
				statement, args := c.query.to_sql(.postgres)!
				lines := db.select[string](tx, 'explain ' + question_marks(statement), ...args)!
				plan := lines.join('\n')
				assert plan.contains('Anti Join') && !plan.contains('SubPlan'), '${c.name}:\n${plan}'
				if c.no_agg {
					assert !statement.to_lower().contains('group by') && !plan.contains('Aggregate'), '${c.name}:\n${statement}\n${plan}'
				}
			}
		})!
	}
}

// These are the Go port's belongs_test.go tests. Its test of a key that
// is a driver.Valuer has no V counterpart: V has no such interface.

fn test_where_belongs_to_keeps_the_parents_models() {
	for b in blogs() {
		ctx := b.ctx
		assert article_titles(where_belongs_to(query[Article](), 'user', b.abigail), ctx) == ['Guest']
		// A BelongsTo with an owner key compares with that column.
		authored := or_where_belongs_to(where_belongs_to(query[Article](), 'author', b.abigail),
			'author', b.nuno)
		assert article_titles(authored, ctx) == ['Second']
	}
}

fn test_where_belongs_to_refuses_the_wrong_parent() {
	ctx := connections()[0]
	assert failure(fn [ctx] () ! {
		where_belongs_to(query[Article](), 'user', Tag{
			id: 1
		}).get(ctx)!
	}) == "model: Article's user refers to a User, not a Tag"
	assert failure(fn [ctx] () ! {
		where_belongs_to(query[User](), 'articles', Article{
			id: 1
		}).get(ctx)!
	}) == "model: where_belongs_to keeps models by a BelongsTo or MorphTo relationship, but User's articles is HasMany: query the related models with model.related"
}

fn test_or_has_joins_the_existence_condition_with_or() {
	for b in blogs() {
		ctx := b.ctx
		// Nuno has no articles, Abigail has one, and only Taylor a profile.
		assert user_names(query[User]().where('name', '=', 'Nuno').or_has('profile'), ctx) == ['Nuno',
			'Taylor']
		assert user_names(or_where_has(query[User]().where('id', '=', b.abigail.id), 'articles',
			popular), ctx) == ['Abigail', 'Taylor']
		assert user_names(query[User]().where('id', '=', b.taylor.id).or_doesnt_have('articles'), ctx) == [
			'Nuno', 'Taylor']
		assert user_names(or_where_doesnt_have(query[User]().where('id', '=', b.nuno.id), 'articles',
			popular), ctx) == ['Abigail', 'Nuno']
	}
}

// These are the Go port's lifecycle_test.go tests that need related
// models; the others are in model_test.v.

fn test_refresh_reloads_the_relationships_the_model_holds() {
	for b in blogs() {
		ctx := b.ctx
		mut taylor := query[User]().with(['articles']).find(ctx, b.taylor.id)!
		mut third := Article{
			user_id:      taylor.id
			author_email: taylor.email
			title:        'Third'
			votes:        1
		}
		create(ctx, mut third)!
		refresh(ctx, mut taylor)!
		assert titles(taylor.articles) == ['Hello', 'Second', 'Third']
		// A relationship the model didn't hold stays unloaded.
		assert taylor.profile == none
	}
}

struct RouteRequestOf {
	ctx    context.Context
	params map[string]string
}

fn (r &RouteRequestOf) deadline() ?time.Time {
	return r.ctx.deadline()
}

fn (r &RouteRequestOf) value(key context.Key) ?context.Any {
	return r.ctx.value(key)
}

fn (mut r RouteRequestOf) done() chan int {
	mut c := r.ctx
	return c.done()
}

fn (mut r RouteRequestOf) err() IError {
	mut c := r.ctx
	return c.err()
}

fn (r &RouteRequestOf) path_value(name string) string {
	return r.params[name] or { '' }
}

fn (r &RouteRequestOf) route_field(_ string) string {
	return ''
}

fn test_nested_routes_find_the_parents_own_child() {
	for b in blogs() {
		ctx := b.ctx
		mine := &RouteRequestOf{
			ctx:    ctx
			params: {
				'article': b.hello.id.str()
			}
		}
		assert related[Article, User](b.taylor, 'articles').from_route(mine, 'article')!.id == b.hello.id
		theirs := &RouteRequestOf{
			ctx:    ctx
			params: {
				'article': b.guest.id.str()
			}
		}
		taylor := b.taylor
		related[Article, User](taylor, 'articles').from_route(theirs, 'article') or {
			assert db.is_not_found(err)
			continue
		}
		assert false, "Taylor's article route found Abigail's article"
	}
}

fn test_route_key_of_a_model_with_its_join_row_is_its_models() {
	tagging := ArticleTag{
		Tag:  Tag{
			id:   7
			name: 'go'
		}
		join: Tagging{
			pinned: true
		}
	}
	assert route_key(tagging, '')! == db.Value(i64(7))
	assert route_key(tagging, 'name')! == db.Value('go')
}

// TestSometimesAndAttachModels from the Go port's model_test.go: a
// validation.Sometimes that the input left out leaves its column alone in
// every write, and join-table writes take related models as well as keys.

struct PartialTag {
pub mut:
	id   i64
	name string
}

fn (t PartialTag) table_name() string {
	return 'partial_tags'
}

struct PartialRole {
	role   string
	pinned bool
}

struct PartialPostTag {
	PartialTag
	join PartialRole @[laravel.model.Join]
}

struct PartialPost {
pub mut:
	id    i64
	title string
	body  ?string
	votes i64

	tags ?[]PartialPostTag @[laravel.model.BelongsToMany(table: 'partial_post_tag', parent_column: 'post_id', related_column: 'tag_id')]
}

fn (p PartialPost) table_name() string {
	return 'partial_posts'
}

fn test_sometimes_and_attach_models() {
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
		'create table partial_posts (id integer primary key autoincrement, title text not null, body text, votes integer not null default 0)',
		'create table partial_tags (id integer primary key autoincrement, name text not null)',
		"create table partial_post_tag (post_id integer not null, tag_id integer not null, role text not null default 'tag', pinned integer not null default 0)",
	] {
		db.exec(ctx, statement)!
	}

	mut post := PartialPost{
		title: 'First'
		body:  'Original'
		votes: 5
	}
	create(ctx, mut post)!

	update(ctx, mut post, {
		'title': validation.Sometimes[string]{
			value:   'Renamed'
			present: true
		}.db_value()
		'body':  validation.Sometimes[?string]{}.db_value()
	})!
	assert post.title == 'Renamed' && post.body or { '' } == 'Original', 'after a partial update: ${post}'

	update(ctx, mut post, {
		'body': validation.Sometimes[?string]{
			value:   none
			present: true
		}.db_value()
	})!
	assert post.body == none, 'expected the body to be cleared, got ${post.body}'

	n := query[PartialPost]().where_eq('id', post.id).update(ctx, {
		'votes': validation.Sometimes[i64]{}.db_value()
	})!
	assert n == 0, 'an update of nothing changed ${n} rows'

	mut go_tag := PartialTag{
		name: 'go'
	}
	mut web_tag := PartialTag{
		name: 'web'
	}
	create(ctx, mut go_tag)!
	create(ctx, mut web_tag)!

	attach(ctx, post, 'tags', [go_tag, web_tag])!
	update_join_row(ctx, post, 'tags', go_tag, {
		'role':   validation.Sometimes[string]{
			value:   'primary'
			present: true
		}.db_value()
		'pinned': validation.Sometimes[bool]{
			value: true
		}.db_value()
	})!

	load(ctx, mut post, ['tags'])!
	tags := post.tags or { [] }
	assert tags.len == 2, 'expected 2 tags, got ${tags.len}'
	for tag in tags {
		if tag.id == go_tag.id {
			assert tag.join.role == 'primary' && !tag.join.pinned, 'go tag join row: ${tag.join}'
		}
	}

	changes := sync_with(ctx, post, 'tags', {
		go_tag.id:  db.Values({
			'role': validation.Sometimes[string]{}.db_value()
		})
		web_tag.id: db.Values({
			'pinned': validation.Sometimes[bool]{
				value:   true
				present: true
			}.db_value()
		})
	})!
	assert changes.updated == [web_tag.id], 'sync_with updated ${changes.updated}, want [${web_tag.id}]'

	removed := detach(ctx, post, 'tags', [web_tag])!
	assert removed == 1, 'detach of a model removed ${removed}'
}
