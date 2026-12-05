module model

import context
import os
import x.json2
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.schema

// These are the Go port's morph_test.go tests. A MorphTo field is an
// optional sum type of the models it can hold, where the Go port has an
// interface and the models listed in laravel.Options.Morphs.

type Commentable = Episode | Video

// Imageable holds Video too: a sum type has two models or more, and the
// Go port's Imageable is only Episode's.
type Imageable = Episode | Video

struct Episode {
pub mut:
	id    i64
	title string

	remarks        ?[]Remark @[laravel.model.MorphMany(name: 'commentable')]
	remarks_count  int       @[laravel.model.WithCount]
	pinned_remarks ?[]Remark @[laravel.model.MorphMany(name: 'commentable', scope: 'highlighted')]
	cover          ?&Cover   @[laravel.model.MorphOne(name: 'imageable')]
	topics         ?[]Topic  @[laravel.model.MorphToMany(name: 'topicable')]
}

fn (e Episode) table_name() string {
	return 'morphtest_episodes'
}

struct Video {
pub mut:
	id   i64
	name string

	remarks ?[]Remark @[laravel.model.MorphMany(name: 'commentable')]
	topics  ?[]Topic  @[laravel.model.MorphToMany(name: 'topicable')]
}

fn (v Video) table_name() string {
	return 'morphtest_videos'
}

fn (v Video) morph_name() string {
	return 'clip'
}

struct Remark {
pub mut:
	id               i64
	body             string
	commentable_type string
	commentable_id   i64

	commentable ?Commentable @[laravel.model.MorphTo]
}

fn (r Remark) table_name() string {
	return 'morphtest_remarks'
}

fn (r Remark) scope(name string, q Builder[Remark]) ?Builder[Remark] {
	if name == 'highlighted' {
		return q.where('body', '=', 'First').or_where('body', '=', 'Nice')
	}
	return none
}

struct Cover {
pub mut:
	id             i64
	url            string
	imageable_type ?string
	imageable_id   ?i64

	imageable ?Imageable @[laravel.model.MorphTo]
}

fn (c Cover) table_name() string {
	return 'morphtest_covers'
}

struct Topic {
pub mut:
	id   i64
	name string

	episodes ?[]Episode @[laravel.model.MorphedByMany(name: 'topicable')]
	videos   ?[]Video   @[laravel.model.MorphedByMany(name: 'topicable')]
}

fn (t Topic) table_name() string {
	return 'morphtest_topics'
}

// MorphBlog is the rows that morphed creates, by name.
struct MorphBlog {
mut:
	ctx    context.Context
	intro  Episode
	outro  Episode
	clip   Video
	rust   Topic
	golang Topic
}

fn morph_connections() []context.Context {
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

// morphed creates the tables of the polymorphic tests and fills them:
//
//   - Intro (id 1) and Outro (id 2) are episodes, and Intro clip (id 1) is
//     a video, so Intro and the clip share an id.
//   - Intro has the remarks First and Second, and the clip has Nice.
//     Orphan refers to episode 99, which doesn't exist.
//   - Intro has the cover intro.png. loose.png belongs to nothing.
//   - Intro is tagged go and rust, and the clip rust.
fn morphed(ctx context.Context) !MorphBlog {
	tables := ['morphtest_episodes', 'morphtest_videos', 'morphtest_remarks', 'morphtest_covers',
		'morphtest_topics', 'topicables']
	for table in tables {
		schema.drop_if_exists(ctx, table)!
	}
	schema.create(ctx, 'morphtest_episodes', fn (mut table schema.Blueprint) {
		table.id()
		table.string('title')
	})!
	schema.create(ctx, 'morphtest_videos', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
	})!
	schema.create(ctx, 'morphtest_remarks', fn (mut table schema.Blueprint) {
		table.id()
		table.string('body')
		table.morphs('commentable')
	})!
	schema.create(ctx, 'morphtest_covers', fn (mut table schema.Blueprint) {
		table.id()
		table.string('url')
		table.nullable_morphs('imageable')
	})!
	schema.create(ctx, 'morphtest_topics', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
	})!
	schema.create(ctx, 'topicables', fn (mut table schema.Blueprint) {
		table.foreign_id('topic_id')
		table.morphs('topicable')
	})!

	mut b := MorphBlog{
		ctx:    ctx
		intro:  Episode{
			title: 'Intro'
		}
		outro:  Episode{
			title: 'Outro'
		}
		clip:   Video{
			name: 'Intro clip'
		}
		golang: Topic{
			name: 'go'
		}
		rust:   Topic{
			name: 'rust'
		}
	}
	create(ctx, mut b.intro)!
	create(ctx, mut b.outro)!
	create(ctx, mut b.clip)!
	create(ctx, mut b.golang)!
	create(ctx, mut b.rust)!

	db.table('morphtest_remarks').insert_many(ctx, [
		db.row({
			'body':             db.Value('First')
			'commentable_type': 'episode'
			'commentable_id':   b.intro.id
		}),
		db.row({
			'body':             db.Value('Second')
			'commentable_type': 'episode'
			'commentable_id':   b.intro.id
		}),
		db.row({
			'body':             db.Value('Nice')
			'commentable_type': 'clip'
			'commentable_id':   b.clip.id
		}),
		db.row({
			'body':             db.Value('Orphan')
			'commentable_type': 'episode'
			'commentable_id':   i64(99)
		}),
	])!
	db.table('morphtest_covers').insert_many(ctx, [
		db.row({
			'url':            db.Value('intro.png')
			'imageable_type': 'episode'
			'imageable_id':   b.intro.id
		}),
		db.row({
			'url':            db.Value('loose.png')
			'imageable_type': db.null
			'imageable_id':   db.null
		}),
	])!
	db.table('topicables').insert_many(ctx, [
		db.row({
			'topic_id':       db.Value(b.golang.id)
			'topicable_type': 'episode'
			'topicable_id':   b.intro.id
		}),
		db.row({
			'topic_id':       db.Value(b.rust.id)
			'topicable_type': 'episode'
			'topicable_id':   b.intro.id
		}),
		db.row({
			'topic_id':       db.Value(b.rust.id)
			'topicable_type': 'clip'
			'topicable_id':   b.clip.id
		}),
	])!
	assert b.intro.id == b.clip.id, 'Intro and the clip share an id, so the type column decides'
	return b
}

fn morph_blogs() []MorphBlog {
	mut out := []MorphBlog{}
	for ctx in morph_connections() {
		out << morphed(ctx) or { panic(err) }
	}
	return out
}

// holder_of names the model a remark holds, such as episode Intro.
fn holder_of(c ?Commentable) string {
	held := c or { return 'none' }
	return match held {
		Episode { 'episode ' + held.title }
		Video { 'video ' + held.name }
	}
}

fn remark_bodies(remarks ?[]Remark) []string {
	return (remarks or { []Remark{} }).map(it.body)
}

fn topic_names(topics ?[]Topic) []string {
	mut out := (topics or { []Topic{} }).map(it.name)
	out.sort()
	return out
}

fn morph_failure(work fn () !) string {
	work() or { return err.msg() }
	return ''
}

fn with_topics(q Builder[Episode]) Builder[Episode] {
	return q.with(['topics'])
}

fn test_morph_to_loads_the_model_each_type_column_names() {
	for b in morph_blogs() {
		ctx := b.ctx
		mut remarks := with_query(query[Remark]().with(['commentable']), 'commentable', with_topics).order_by('id').get(ctx)!
		assert remarks.map(holder_of(it.commentable)) == ['episode Intro', 'episode Intro',
			'video Intro clip', 'none']
		first := remarks[0].commentable or { Commentable(Video{}) }
		if first is Episode {
			assert topic_names(first.topics) == ['go', 'rust']
		} else {
			assert false, 'the first remark holds a video'
		}
		// Only the episodes' query loads topics.
		third := remarks[2].commentable or { Commentable(Episode{}) }
		if third is Video {
			assert third.topics == none
		} else {
			assert false, 'the third remark holds an episode'
		}

		covers := query[Cover]().with(['imageable']).order_by('id').get(ctx)!
		image := covers[0].imageable or { Imageable(Video{}) }
		assert image is Episode && (image as Episode).title == 'Intro'
		assert covers[1].imageable == none

		mut orphan := remarks[3]
		orphan.commentable = Commentable(Episode{
			title: 'Held'
		})
		load_missing(ctx, mut remarks[0], ['commentable'])!
		load(ctx, mut orphan, ['commentable'])!
		// Episode 99 is gone.
		assert orphan.commentable == none
	}
}

@[heap]
struct MorphCounter {
mut:
	queries int
}

fn test_morph_to_loads_each_type_with_one_query() {
	mut counter := &MorphCounter{}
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
	ctx := db.with_database(bg, database)
	morphed(ctx)!
	counter.queries = 0
	query[Remark]().with(['commentable']).get(ctx)!
	assert counter.queries == 3
}

fn test_morph_to_an_unknown_type_is_an_error() {
	for b in morph_blogs() {
		ctx := b.ctx
		db.table('morphtest_remarks').insert(ctx, {
			'body':             db.Value('Lost')
			'commentable_type': 'podcast'
			'commentable_id':   1
		})!
		assert morph_failure(fn [ctx] () ! {
			query[Remark]().with(['commentable']).get(ctx)!
		}) == 'model: a Remark\'s commentable_type is "podcast", but no model of Commentable has that morph name'
	}
}

fn test_morph_many_reads_only_its_own_types_rows() {
	for b in morph_blogs() {
		ctx := b.ctx
		episodes := query[Episode]().with(['remarks', 'cover', 'topics']).with_count(['remarks']).order_by('id').get(ctx)!
		intro := episodes[0]
		outro := episodes[1]
		assert remark_bodies(intro.remarks) == ['First', 'Second'] && intro.remarks_count == 2
		assert outro.remarks != none && remark_bodies(outro.remarks).len == 0
		assert outro.remarks_count == 0 && outro.cover == none && topic_names(outro.topics).len == 0
		cover := intro.cover or { &Cover{} }
		assert cover.url == 'intro.png'
		assert topic_names(intro.topics) == ['go', 'rust']

		clip := query[Video]().with(['remarks', 'topics']).find(ctx, b.clip.id)!
		assert remark_bodies(clip.remarks) == ['Nice'] && topic_names(clip.topics) == ['rust']

		rust := query[Topic]().with(['episodes', 'videos']).find(ctx, b.rust.id)!
		episodes_of := rust.episodes or { []Episode{} }
		videos_of := rust.videos or { []Video{} }
		assert episodes_of.map(it.title) == ['Intro'] && videos_of.map(it.name) == ['Intro clip']

		bodies := related[Remark, Video](b.clip, 'remarks').to_query().pluck[string](ctx, 'body')!
		assert bodies == ['Nice']
		// A scope's or stays inside the relationship's type condition.
		pinned := query[Episode]().with(['pinned_remarks']).order_by('id').get(ctx)!
		assert remark_bodies(pinned[0].pinned_remarks) == ['First']
	}
}

fn remarks_kept(q Builder[Remark], ctx context.Context) []string {
	found := q.order_by('body').get(ctx) or { panic(err) }
	return found.map(it.body)
}

fn titled_intro(q Builder[Episode]) Builder[Episode] {
	return q.where('title', '=', 'Intro')
}

fn any_video(q Builder[Video]) Builder[Video] {
	return q
}

fn test_has_filters_through_polymorphic_relationships() {
	for b in morph_blogs() {
		ctx := b.ctx
		remarks := query[Remark]()
		assert remarks_kept(remarks.has('commentable'), ctx) == ['First', 'Nice', 'Second']
		assert remarks_kept(remarks.doesnt_have('commentable'), ctx) == ['Orphan']
		assert remarks_kept(where_has(remarks, 'commentable', titled_intro), ctx) == ['First',
			'Second']
		assert remarks_kept(where_has(remarks, 'commentable', any_video), ctx) == ['Nice']
		assert remarks_kept(where_doesnt_have(remarks, 'commentable', titled_intro), ctx) == ['Nice',
			'Orphan']
		assert remarks_kept(remarks.where('body', '=', 'Nice').or_doesnt_have('commentable'), ctx) == [
			'Nice', 'Orphan']

		loose := query[Cover]().doesnt_have('imageable').to_query().pluck[string](ctx, 'url')!
		assert loose == ['loose.png']

		episodes := query[Episode]().has('remarks').get(ctx)!
		assert episodes.map(it.title) == ['Intro']
		untagged := query[Episode]().doesnt_have('topics').get(ctx)!
		assert untagged.map(it.title) == ['Outro']
		tagged_go := where_belongs_to(query[Remark](), 'commentable', b.clip).get(ctx)!
		assert tagged_go.map(it.body) == ['Nice']
	}
}

struct TopicableRow {
	topic_id       i64
	topicable_type string
	topicable_id   i64
}

fn test_polymorphic_writes_set_the_type_column() {
	for b in morph_blogs() {
		ctx := b.ctx
		mut remark := Remark{
			body: 'Last'
		}
		create_related(ctx, b.outro, 'remarks', mut remark)!
		assert remark.commentable_type == 'episode' && remark.commentable_id == b.outro.id

		associate(mut remark, 'commentable', b.clip)!
		assert remark.commentable_type == 'clip' && remark.commentable_id == b.clip.id
		assert holder_of(remark.commentable) == 'video Intro clip'
		assert associated(remark, 'commentable')!
		save(ctx, mut remark)!
		remark.commentable = none
		load(ctx, mut remark, ['commentable'])!
		assert holder_of(remark.commentable) == 'video Intro clip'

		mut cover := Cover{
			url: 'outro.png'
		}
		associate(mut cover, 'imageable', b.outro)!
		create(ctx, mut cover)!
		assert (cover.imageable_type or { '' }) == 'episode' && (cover.imageable_id or { 0 }) == b.outro.id

		changes := sync(ctx, b.clip, 'topics', [b.golang.id])!
		assert changes.attached == [b.golang.id] && changes.detached == [b.rust.id]
		mut php := Topic{
			name: 'php'
		}
		create_related(ctx, b.clip, 'topics', mut php)!
		attach(ctx, b.outro, 'topics', [b.rust.id])!
		detach(ctx, b.clip, 'topics', [b.golang.id])!

		rows := db.table('topicables').order_by('topicable_type').order_by('topicable_id').order_by('topic_id').get[TopicableRow](ctx)!
		got := rows.map('${it.topicable_type} ${it.topicable_id}: ${it.topic_id}')
		// Intro's rows are untouched by the clip's sync.
		assert got == ['clip ${b.clip.id}: ${php.id}', 'episode ${b.intro.id}: ${b.golang.id}',
			'episode ${b.intro.id}: ${b.rust.id}', 'episode ${b.outro.id}: ${b.rust.id}']
	}
}

fn test_find_morph_finds_the_model_a_type_and_key_name() {
	for b in morph_blogs() {
		ctx := b.ctx
		clip := find_morph[Commentable](ctx, 'clip', b.clip.id.str())!
		assert holder_of(clip) == 'video Intro clip'
		outro := find_morph[Commentable](ctx, 'episode', b.outro.id)!
		assert holder_of(outro) == 'episode Outro'
		for name, key in {
			'video':   db.Value(b.clip.id)
			'episode': db.Value(i64(99))
		} {
			find_morph[Commentable](ctx, name, key) or {
				assert err is db.NotFoundError, err.msg()
				continue
			}
			assert false, 'find_morph(${name}) found a model'
		}
		find_morph[Commentable](ctx, 'episode', 'hello') or {
			assert err is db.NotFoundError, err.msg()
			continue
		}
		assert false, 'find_morph found an episode with the key hello'
	}
}

// V's JSON writes a sum type's value with its type's name in _type, so a
// decoder can tell the models apart, where the Go port writes the model
// alone.
fn test_loaded_morph_to_encodes_as_its_model() {
	mut remark := Remark{
		id:   4
		body: 'Great video!'
	}
	associate(mut remark, 'commentable', Video{
		id:   1
		name: 'Intro'
	})!
	assert json2.encode(remark) == '{"id":4,"body":"Great video!","commentable_type":"clip","commentable_id":1,"commentable":{"id":1,"name":"Intro","_type":"Video"}}'
}

// Untagged counts a MorphTo relationship.
struct Untagged {
	id                i64
	commentable_type  string
	commentable_id    i64
	commentable       ?Commentable @[laravel.model.MorphTo]
	commentable_count int          @[laravel.model.WithCount]
}

// Concrete holds a model in a MorphTo field.
struct Concrete {
	id          i64
	commentable ?&Episode @[laravel.model.MorphTo]
}

// Unnamed is a MorphMany relationship without its name.
struct Unnamed {
	id      i64
	remarks ?[]Remark @[laravel.model.MorphMany]
}

// Misnamed names a MorphTo relationship its related model doesn't have.
struct Misnamed {
	id      i64
	remarks ?[]Remark @[laravel.model.MorphMany(name: 'body')]
}

// Uncommentable reads remarks but isn't a Commentable.
struct Uncommentable {
	id      i64
	remarks ?[]Remark @[laravel.model.MorphMany(name: 'commentable')]
}

fn any_topic(q Builder[Topic]) Builder[Topic] {
	return q
}

type Twins = Episode | Twin

// Twin has Episode's morph name.
struct Twin {
	id i64
}

fn (t Twin) morph_name() string {
	return 'episode'
}

struct TwinRemark {
	id            i64
	twin_type     string
	twin_id       i64
	twin          ?Twins @[laravel.model.MorphTo]
}

fn test_polymorphic_mistakes_are_errors_with_the_fix() {
	ctx := morph_connections()[0]
	cases := {
		'nested past morph to':         fn [ctx] () ! {
			query[Remark]().with(['commentable.topics']).get(ctx)!
		}
		'count a morph to':             fn [ctx] () ! {
			query[Remark]().with_count(['commentable']).get(ctx)!
		}
		'count field on a morph to':    fn [ctx] () ! {
			query[Untagged]().get(ctx)!
		}
		'morph to a model':             fn [ctx] () ! {
			query[Concrete]().get(ctx)!
		}
		'no name':                      fn [ctx] () ! {
			query[Unnamed]().get(ctx)!
		}
		'name of a column':             fn [ctx] () ! {
			query[Misnamed]().has('remarks').get(ctx)!
		}
		'parent outside the sum type':  fn [ctx] () ! {
			query[Uncommentable]().has('remarks').get(ctx)!
		}
		'builder of another model':     fn [ctx] () ! {
			where_has(query[Remark](), 'commentable', any_topic).get(ctx)!
		}
		'associate another model':      fn () ! {
			mut remark := Remark{}
			associate(mut remark, 'commentable', Topic{
				id: 1
			})!
		}
		'related through morph to':     fn [ctx] () ! {
			related[Episode, Remark](Remark{
				id: 1
			}, 'commentable').get(ctx)!
		}
		'two models with one name':     fn [ctx] () ! {
			query[TwinRemark]().get(ctx)!
		}
		'find_morph of a model':        fn [ctx] () ! {
			find_morph[Episode](ctx, 'episode', 1)!
		}
	}
	wants := {
		'nested past morph to':         'model: Remark\'s commentable is a MorphTo relationship, so "commentable.topics" can\'t load past it: load each model\'s relationships with model.with_query'
		'count a morph to':             "model: Remark's commentable is a MorphTo relationship, which refers to one model, so it has no count: filter with has instead"
		'count field on a morph to':    'model: Untagged.commentable_count counts a MorphTo relationship, which refers to one model, so it has no count: filter with has instead'
		'morph to a model':             "model: Concrete.commentable is a MorphTo relationship, so it's an optional sum type of the models it can hold, such as ?Commentable for `type Commentable = Post | Video`"
		'no name':                      "model: Unnamed.remarks is a MorphMany relationship, so its attribute names the MorphTo relationship or the join table's columns it reads, as in @[laravel.model.MorphMany(name: 'commentable')]"
		'name of a column':             'model: Remark has no relationship "body": its relationships are commentable'
		'parent outside the sum type':  "model: Uncommentable's remarks reads Remark's commentable, which holds a Commentable, but Uncommentable isn't one of its models"
		'builder of another model':     "model: the commentable relationship holds a Commentable, but where_has was given a function of a model.Builder[Topic], and Topic isn't one of its models"
		'associate another model':      "model: Remark's commentable holds a Commentable, but associate was given a Topic, which isn't one of its models"
		'related through morph to':     "model: Remark's commentable is a MorphTo relationship, which related can't query: load it with model.load, or read it with model.find_morph"
		'two models with one name':     'model: Episode and Twin in Twins both have the morph name "episode": give one a morph_name method'
		'find_morph of a model':        "model: find_morph's type argument is a MorphTo relationship's sum type, such as Commentable, but model.Episode isn't a sum type"
	}
	for name, use in cases {
		assert morph_failure(use) == wants[name], name
	}
}

fn morph_question_marks(statement string) string {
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

fn test_morph_doesnt_have_plans_anti_join_on_postgres() {
	for b in morph_blogs() {
		ctx := b.ctx
		if db.dialect_of(ctx)! != .postgres {
			continue
		}
		db.exec(ctx, "insert into morphtest_episodes (title) select 'Ep ' || g from generate_series(1, 5000) g")!
		db.exec(ctx, "insert into morphtest_videos (name) select 'Vid ' || g from generate_series(1, 5000) g")!
		db.exec(ctx, "insert into morphtest_remarks (commentable_type, commentable_id, body) select case when g % 2 = 0 then 'episode' else 'clip' end, g, 'Body ' || g from generate_series(1, 2000) g")!
		for table in ['morphtest_episodes', 'morphtest_videos', 'morphtest_remarks'] {
			db.exec(ctx, 'analyze ' + table)!
		}
		db.transaction(ctx, fn (tx context.Context) ! {
			db.exec(tx, "set local work_mem = '64kB'")!
			statement, args := query[Remark]().doesnt_have('commentable').to_sql(.postgres)!
			lines := db.select[string](tx, 'explain ' + morph_question_marks(statement), ...args)!
			plan := lines.join('\n')
			assert plan.contains('Anti Join') && !plan.contains('SubPlan'), plan
		})!
	}
}

fn test_where_belongs_to_a_morph_parent_compares_its_type() {
	for b in morph_blogs() {
		ctx := b.ctx
		// Intro and the clip share an id, so only the type tells them apart.
		on_intro := where_belongs_to(query[Remark](), 'commentable', b.intro).order_by('id').get(ctx)!
		assert on_intro.map(it.body) == ['First', 'Second']
		on_clip := where_belongs_to(query[Remark](), 'commentable', b.clip).get(ctx)!
		assert on_clip.map(it.body) == ['Nice']
		assert morph_failure(fn [ctx] () ! {
			where_belongs_to(query[Remark](), 'commentable', Topic{
				id: 1
			}).get(ctx)!
		}) == "model: Remark's commentable holds a Commentable, but where_belongs_to was given a Topic, which isn't one of its models"
	}
}
