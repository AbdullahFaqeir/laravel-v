// Jobs that hold models, as the Go port's queued_models_test.go checks
// them, on SQLite: the queue stores their keys and reads the rows again
// before each attempt.
module laraveltest

import context
import os
import sync
import laravel
import laravel.config
import laravel.db
import laravel.db.sqlite
import laravel.event
import laravel.log
import laravel.model
import laravel.queue
import laravel.queuetest
import laravel.schema

@[heap]
struct ModelNotes {
mut:
	mu &sync.Mutex = sync.new_mutex()
	m  map[string][]string
}

const model_notes = &ModelNotes{}

fn model_note(key string, what string) {
	mut n := model_notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	mut list := n.m[key] or { []string{} }
	list << what
	n.m[key] = list
}

fn model_noted(key string) []string {
	mut n := model_notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	return (n.m[key] or { []string{} }).clone()
}

struct JobUser {
	id    i64
	name  string
	posts ?[]JobPost @[laravel.model.HasMany(foreign_key: 'user_id')]
}

fn (u JobUser) table_name() string {
	return 'apptest_job_users'
}

struct JobPost {
	id      i64
	user_id i64
	title   string
}

fn (p JobPost) table_name() string {
	return 'apptest_job_posts'
}

// GreetJob notes the names and titles its models hold when it runs.
struct GreetJob {
	key    string
	user   JobUser   @[laravel.queue.Model]
	editor ?JobUser  @[laravel.queue.Model]
	posts  []JobPost @[laravel.queue.Model]
}

fn (j GreetJob) job_options() queue.Options {
	return queue.Options{
		tries:                    3
		fail_when_missing_models: true
	}
}

fn (j GreetJob) handle(ctx context.Context) ! {
	mut editor := 'none'
	if e := j.editor {
		editor = e.name
	}
	loaded := (j.user.posts or { []JobPost{} }).len
	model_note(j.key, '${j.user.name}, ${loaded} posts loaded, editor ${editor}, ${j.posts.map(it.title)}')
}

fn (j GreetJob) failed(ctx context.Context, err IError) ! {
	model_note(j.key, 'failed')
}

struct ForgetJob {
	key  string
	user JobUser @[laravel.queue.Model]
}

fn (j ForgetJob) handle(ctx context.Context) ! {
	model_note(j.key, 'forgot ${j.user.name}')
}

struct JobRegion {
	id   i64
	name string
}

fn (r JobRegion) table_name() string {
	return 'apptest_job_regions'
}

struct SummarizeJob {
	key    string
	region JobRegion @[laravel.queue.Model(connection: 'reporting')]
}

fn (j SummarizeJob) handle(ctx context.Context) ! {
	model_note(j.key, 'summarized ${j.region.name}')
}

const model_jobs = [queue.job[GreetJob](), queue.job[ForgetJob](), queue.job[ModelNoteJob](),
	queue.job[ModelBatchNotes](), queue.job[WelcomeCallback](), queue.job[StrictWelcomeCallback]()]

fn create_job_model_tables(ctx context.Context) ! {
	schema.create(ctx, 'apptest_job_users', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
	})!
	schema.create(ctx, 'apptest_job_posts', fn (mut table schema.Blueprint) {
		table.id()
		table.big_integer('user_id')
		table.string('title')
	})!
}

@[heap]
struct ModelLogs {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	lines []string
}

fn (mut l ModelLogs) write(buf []u8) !int {
	l.mu.lock()
	l.lines << buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn (mut l ModelLogs) all() string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.lines.join('')
}

fn models_options(key string, logs &ModelLogs, jobs []queue.Definition) laravel.Options {
	mut all := model_jobs.clone()
	all << jobs
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		jobs:       all
		env:        {
			'APP_ENV':          'testing'
			'QUEUE_CONNECTION': 'database'
		}
		logger:     log.new(log.new_text_handler(logs, level: log.level_info))
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
			db.Migration{
				name: '2026_12_06_000000_create_job_model_tables'
				run:  create_job_model_tables
			},
		]
		listeners:  [
			laravel.Listener(event.listen(fn [key] (_ context.Context, e queue.JobProcessed) ! {
				model_note(key + '/processed', '${e.job.name.all_after_last('.')} ${e.outcome}')
			})),
		]
	}
}

// models_client is an application whose jobs go to its database queue,
// with the job models' tables, which notes each processed job's outcome
// under key/processed.
fn models_client(key string, logs &ModelLogs, jobs ...queue.Definition) &Client {
	return new(models_options(key, logs, jobs), refresh_database: true)
}

fn create_user(ctx context.Context, name string) !JobUser {
	mut u := JobUser{
		name: name
	}
	model.create(ctx, mut u)!
	return u
}

fn create_post(ctx context.Context, user JobUser, title string) !JobPost {
	mut p := JobPost{
		user_id: user.id
		title:   title
	}
	model.create(ctx, mut p)!
	return p
}

fn test_model_fields_are_stored_as_keys_and_read_again_before_the_job_runs() {
	key := 'stored-${os.getpid()}'
	c := models_client(key, &ModelLogs{})
	ctx := c.context()
	mut ada := create_user(ctx, 'Ada')!
	grace := create_user(ctx, 'Grace')!
	first := create_post(ctx, ada, 'First')!
	second := create_post(ctx, ada, 'Second')!
	third := create_post(ctx, ada, 'Third')!
	ada = JobUser{
		...ada
		posts: [first]
	}

	queue.bulk(ctx, [
		GreetJob{
			key:    key
			user:   ada
			editor: grace
			posts:  [third, first, second]
		},
		GreetJob{
			key:  key
			user: grace
		},
	])!
	payloads := db.table('jobs').order_by('id').pluck[string](ctx, 'payload')!
	want := '"data":{"key":"${key}","user":${ada.id},"editor":${grace.id},"posts":[${third.id},${first.id},${second.id}]}'
	assert payloads[0].contains(want), 'the queue stored ${payloads[0]}, want the models\' IDs, as in ${want}'
	want_grace := '"user":${grace.id},"editor":null,"posts":[]'
	assert payloads[1].contains(want_grace), 'the queue stored ${payloads[1]}, want ${want_grace}'

	db.table('apptest_job_users').where('id', '=', ada.id).update(ctx, {
		'name': 'Ada Lovelace'
	})!
	model.delete(ctx, second)!
	c.command('queue:work --stop-when-empty').assert_successful()

	assert model_noted(key) == ["Ada Lovelace, 0 posts loaded, editor Grace, ['Third', 'First']",
		"Grace, 0 posts loaded, editor none, []"], 'the jobs should see the rows as they were when they ran, in the stored order, without the deleted post'
	c.assert_database_count('jobs', 0)
}

fn test_fail_when_missing_models_fails_the_job_for_good_without_its_failed_method() {
	key := 'strict-${os.getpid()}'
	c := models_client(key, &ModelLogs{})
	ctx := c.context()
	ada := create_user(ctx, 'Ada')!
	grace := create_user(ctx, 'Grace')!
	id := queue.dispatch(ctx, GreetJob{
		key:    key
		user:   ada
		editor: grace
	})!
	model.delete(ctx, grace)!

	result := c.command('queue:work --stop-when-empty').assert_successful()
	assert !result.stderr.contains('retrying'), 'the worker retried the job, though its row is gone:\n${result.stderr}'
	assert model_noted(key).len == 0, 'the job noted ${model_noted(key)}, want neither handle nor failed to run'
	c.assert_database_count('jobs', 0)
	c.assert_database_has('failed_jobs', {
		'job_id': db.Value(id)
		'error':  "queue: the job laraveltest.GreetJob can't run, because no laraveltest.JobUser has the ID ${grace.id} any more"
	})
}

fn test_a_job_whose_model_is_gone_is_deleted() {
	key := 'gone-${os.getpid()}'
	mut logs := &ModelLogs{}
	c := models_client(key, logs)
	ctx := c.context()
	ada := create_user(ctx, 'Ada')!
	queue.dispatch(ctx, ForgetJob{
		key:  key
		user: ada
	})!
	model.delete(ctx, ada)!

	c.command('queue:work --stop-when-empty').assert_successful()
	assert model_noted(key).len == 0, 'noted ${model_noted(key)}, want the job deleted without running'
	want := 'level=INFO msg="deleted a queued job whose models are gone" error="queue: the job laraveltest.ForgetJob can\'t run, because no laraveltest.JobUser has the ID ${ada.id} any more"'
	assert logs.all().contains(want), 'the worker logged\n${logs.all()}\nwant it to log the deleted job, as in ${want}'
	c.assert_database_count('jobs', 0).assert_database_count('failed_jobs', 0)
	assert model_noted(key + '/processed') == ['ForgetJob missing models']
}

fn test_a_model_field_reads_from_the_connection_its_attribute_names() {
	key := 'reporting-${os.getpid()}'
	dir := os.join_path(os.temp_dir(), 'lv_reporting_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	url := 'sqlite://${dir}/reporting.sqlite'
	c := new(laravel.Options{
		...models_options(key, &ModelLogs{}, [queue.job[SummarizeJob]()])
		configure: fn [url] (mut cfg config.Config, mut _ config.Env) {
			cfg.database.connections['reporting'] = config.Connection{
				url: url
			}
		}
	}, refresh_database: true)
	reporting := db.connection(c.context(), 'reporting')
	schema.create(reporting, 'apptest_job_regions', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
	})!
	mut north := JobRegion{
		name: 'North'
	}
	model.create(reporting, mut north)!

	queue.dispatch(c.context(), SummarizeJob{
		key:    key
		region: north
	})!
	db.table('apptest_job_regions').where('id', '=', north.id).update(reporting, {
		'name': 'North East'
	})!
	c.command('queue:work --stop-when-empty').assert_successful()

	assert model_noted(key) == ['summarized North East'], 'the region should be read again from the reporting connection'
}

fn test_dispatch_sync_in_a_transaction_reads_its_models_through_it() {
	key := 'sync-models-${os.getpid()}'
	c := new(laravel.Options{
		...models_options(key, &ModelLogs{}, [])
		env: {
			'APP_ENV': 'testing'
		}
	}, refresh_database: true)
	db.transaction(c.context(), fn [key] (ctx context.Context) ! {
		ada := create_user(ctx, 'Ada')!
		queue.dispatch_sync(ctx, GreetJob{
			key:  key
			user: ada
		})!
	})!
	assert model_noted(key) == ['Ada, 0 posts loaded, editor none, []'], 'the job should find the row the transaction created'
}

fn test_the_fake_reads_models_back_without_their_relationships() {
	c := new(laravel.Options{
		root:    '/nonexistent-laravel-root'
		drivers: [sqlite.driver]
		jobs:    model_jobs
		env:     {
			'APP_ENV':      'testing'
			'DATABASE_URL': 'sqlite::memory:'
		}
	}, Setup{})
	fake := queuetest.new(c.context())
	ada := JobUser{
		id:    7
		name:  'Ada'
		posts: [JobPost{
			id:    1
			title: 'First'
		}]
	}
	queue.dispatch(c.context(), GreetJob{
		user:   ada
		editor: ada
		posts:  ada.posts or { []JobPost{} }
	})!

	pushed := fake.pushed[GreetJob]()
	assert pushed.len == 1
	job := pushed[0].job
	editor := job.editor or { panic('the fake lost the editor') }
	assert job.user.name == 'Ada' && job.user.posts == none && editor.posts == none
		&& job.posts.len == 1 && job.posts[0].title == 'First', 'the fake read back ${job}, want the models without their posts'
	assert (ada.posts or { []JobPost{} }).len == 1, "reading the job back changed the dispatched user's posts"
}

struct NotAModel {
	name string @[laravel.queue.Model]
}

fn (j NotAModel) handle(ctx context.Context) ! {}

struct UnknownConnection {
	user JobUser @[laravel.queue.Model(connection: 'archive')]
}

fn (j UnknownConnection) handle(ctx context.Context) ! {}

fn test_job_model_mistakes_stop_the_application() {
	problem := queue_model_problem(laravel.Options{
		root:    '/nonexistent-laravel-root'
		drivers: [sqlite.driver]
		jobs:    [queue.job[NotAModel](), queue.job[UnknownConnection]()]
		env:     {
			'APP_ENV':      'testing'
			'DATABASE_URL': 'sqlite::memory:'
		}
	})
	for want in ["the field laraveltest.NotAModel.name is marked @[laravel.queue.Model], so it holds a model, an option of one, or a list of them: model: a model is a struct with an id field, but string isn't a struct",
		'reads its user field from the database connection "archive", which isn\'t in config.database.connections'] {
		assert problem.contains(want), 'the application started with ${problem}, want a problem containing ${want}'
	}
}

fn test_a_job_cant_hold_a_model_without_an_id() {
	c := new(laravel.Options{
		root:    '/nonexistent-laravel-root'
		drivers: [sqlite.driver]
		jobs:    model_jobs
		env:     {
			'APP_ENV':      'testing'
			'DATABASE_URL': 'sqlite::memory:'
		}
	}, Setup{})
	queue.dispatch(c.context(), GreetJob{
		user: JobUser{
			name: 'Ada'
		}
	}) or {
		want := "GreetJob's user field holds a laraveltest.JobUser with no ID: create it before you dispatch the job"
		assert err.msg().contains(want), 'dispatch returned ${err.msg()}, want an error containing ${want}'
		return
	}
	assert false, 'the job was dispatched'
}

fn queue_model_problem(opts laravel.Options) string {
	try_new(opts, Setup{}) or { return err.msg() }
	return ''
}

struct ModelNoteJob {
	key  string
	note string
}

fn (j ModelNoteJob) handle(ctx context.Context) ! {
	model_note(j.key, j.note)
}

struct ModelBatchNotes {
	key string
}

fn (c ModelBatchNotes) then(ctx context.Context, batch &queue.Batch) ! {
	model_note(c.key, 'then ${batch.processed_jobs()}/${batch.total_jobs}')
}

fn (c ModelBatchNotes) catch(ctx context.Context, batch ?&queue.Batch, err IError) ! {
	model_note(c.key, 'catch')
}

fn (c ModelBatchNotes) finally(ctx context.Context, batch &queue.Batch) ! {
	model_note(c.key, 'finally cancelled=${batch.cancelled()}')
}

// WelcomeCallback notes the user's name when its batch finishes.
struct WelcomeCallback {
	key  string
	user JobUser @[laravel.queue.Model]
}

fn (c WelcomeCallback) then(ctx context.Context, batch &queue.Batch) ! {
	model_note(c.key, 'welcome ${c.user.name}')
}

// StrictWelcomeCallback is a WelcomeCallback that fails when its user is
// gone.
struct StrictWelcomeCallback {
	key  string
	user JobUser @[laravel.queue.Model]
}

fn (c StrictWelcomeCallback) job_options() queue.Options {
	return queue.Options{
		fail_when_missing_models: true
	}
}

fn (c StrictWelcomeCallback) then(ctx context.Context, batch &queue.Batch) ! {
	model_note(c.key, 'strict welcome ${c.user.name}')
}

// The Go port's TestAJobWhoseModelIsGoneIsDeletedAndEndsItsChain.
fn test_a_job_whose_model_is_gone_ends_its_chain_and_is_skipped_in_its_batch() {
	key := 'gone-chain-${os.getpid()}'
	c := models_client(key, &ModelLogs{})
	ctx := c.context()
	ada := create_user(ctx, 'Ada')!
	queue.chain(queue.step(ForgetJob{ key: key, user: ada }), queue.step(ModelNoteJob{
		key:  key
		note: 'next'
	})).dispatch(ctx)!
	model.delete(ctx, ada)!
	c.command('queue:work --stop-when-empty').assert_successful()
	assert model_noted(key).len == 0, 'noted ${model_noted(key)}, want the job deleted and its chain ended'
	c.assert_database_count('jobs', 0).assert_database_count('failed_jobs', 0)

	batched := key + '/batch'
	grace := create_user(ctx, 'Grace')!
	cbs := queue.callback(ModelBatchNotes{ key: batched })
	queue.batch(queue.step(ForgetJob{ key: batched, user: grace }), queue.step(ModelNoteJob{
		key:  batched
		note: 'b'
	})).then(cbs).catch(cbs).finally(cbs).dispatch(ctx)!
	model.delete(ctx, grace)!
	c.command('queue:work --stop-when-empty').assert_successful()
	got := model_noted(batched)
	assert got.len == 3 && got[0] == 'b' && got[1].starts_with('then ') && got[2] == 'finally cancelled=false', 'noted ${got}, want the batch to skip the deleted job and finish'
}

// The Go port's TestACallbackWhoseModelIsGoneIsSkippedUnlessItAsksToFail.
fn test_a_callback_whose_model_is_gone_is_skipped_unless_it_asks_to_fail() {
	key := 'callbacks-${os.getpid()}'
	mut logs := &ModelLogs{}
	c := models_client(key, logs)
	ctx := c.context()
	ada := create_user(ctx, 'Ada')!
	grace := create_user(ctx, 'Grace')!
	queue.batch(queue.step(ModelNoteJob{ key: key, note: 'job' })).then(queue.callback(WelcomeCallback{
		key:  key
		user: grace
	}), queue.callback(StrictWelcomeCallback{
		key:  key
		user: grace
	}), queue.callback(WelcomeCallback{
		key:  key
		user: ada
	})).dispatch(ctx)!
	model.delete(ctx, grace)!

	c.command('queue:work --stop-when-empty').assert_successful()
	assert model_noted(key) == ['job', 'welcome Ada'], 'noted ${model_noted(key)}, want the callbacks whose user is gone skipped'
	missing := "Callback can't run, because no laraveltest.JobUser has the ID ${grace.id} any more"
	skipped := 'level=INFO msg="skipped a batch callback whose models are gone" callback=laraveltest.WelcomeCallback error="queue: the job laraveltest.Welcome' +
		missing
	failed := 'level=ERROR msg="queue: the job laraveltest.StrictWelcome' + missing
	assert logs.all().contains(skipped) && logs.all().contains(failed), 'the worker logged\n${logs.all()}'
}
