// Unique jobs in an application, on SQLite's database queue, as Laravel's
// UniqueJobTest checks them (neither the Go nor the Rust port has unique
// jobs): a second dispatch is skipped while the lock is held, the lock goes
// when the job ends but stays across retries and releases, and goes as the
// job starts with unique_until_processing, without taking a later
// dispatch's lock.
module laraveltest

import context
import sync
import time
import laravel
import laravel.cache
import laravel.db
import laravel.db.sqlite
import laravel.event
import laravel.queue
import laravel.queuetest

struct UniqueRuns {
mut:
	mu   sync.Mutex
	runs map[string][]string
}

const unique_runs = &UniqueRuns{}

fn unique_ran(key string, what string) {
	mut r := unique_runs
	r.mu.lock()
	r.runs[key] << what
	r.mu.unlock()
}

fn unique_runs_of(key string) []string {
	mut r := unique_runs
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return (r.runs[key] or { []string{} }).clone()
}

// UniqueTestJob is unique by its key, and can fail, retry or release.
struct UniqueTestJob {
	key     string
	fail    bool
	release bool
	tries   int
	until   bool
	via     string
	unique  string
}

fn (j UniqueTestJob) unique_id() string {
	return j.key
}

fn (j UniqueTestJob) job_options() queue.Options {
	return queue.Options{
		tries:                   if j.tries > 0 { j.tries } else { 1 }
		unique_for:              if j.unique != '' { time.minute } else { 0 }
		unique_until_processing: j.until
		unique_via:              j.via
	}
}

fn (j UniqueTestJob) handle(_ context.Context) ! {
	unique_ran(j.key, 'handled')
	if j.release && unique_runs_of(j.key).len == 1 {
		return queue.release(0)
	}
	if j.fail {
		return error('the job failed')
	}
}

fn unique_client(listeners []laravel.Listener) &Client {
	return new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		jobs:       [queue.job[UniqueTestJob](), queue.job[UniqueDebouncedJob]()]
		listeners:  listeners
		migrations: [
			db.Migration{
				name: '0001_01_01_000001_create_cache_table'
				run:  cache.create_tables
			},
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		env:        {
			'APP_ENV':          'testing'
			'QUEUE_CONNECTION': 'database'
			'CACHE_STORE':      'database'
		}
	}, refresh_database: true)
}

fn unique_lock_key(key string) string {
	return 'laravel_unique_job:laraveltest.UniqueTestJob:' + key
}

// lock_free reports whether a job's lock is free, as Laravel's tests do by
// taking it, and gives it back.
fn lock_free(ctx context.Context, key string) bool {
	held := cache.from(ctx).lock(unique_lock_key(key), 10 * time.second)
	if !(held.acquire(ctx) or { false }) {
		return false
	}
	_ := held.release(ctx) or { false }
	return true
}

fn unique_key_for(name string) string {
	return 'unique-${name}-${time.now().unix_nano()}'
}

fn test_a_unique_job_isnt_queued_while_its_lock_is_held() {
	mut skipped := &UniqueRuns{}
	c := unique_client([
		event.listen(fn [mut skipped] (_ context.Context, e queue.UniqueJobSkipped) ! {
			skipped.mu.lock()
			skipped.runs['skipped'] << '${e.job} on ${e.connection}:${e.queue}'
			skipped.mu.unlock()
		}),
	])
	ctx := c.context()
	key := unique_key_for('once')
	first := queue.dispatch(ctx, UniqueTestJob{ key: key })!
	assert first != ''
	assert !lock_free(ctx, key)
	second := queue.dispatch(ctx, UniqueTestJob{ key: key })!
	assert second == '', 'the second dispatch returned the ID ${second}, want none'
	c.assert_database_count('jobs', 1)
	skipped.mu.lock()
	heard := skipped.runs['skipped'] or { []string{} }
	skipped.mu.unlock()
	assert heard == ['laraveltest.UniqueTestJob on database:default']

	// Another unique ID is another lock.
	assert queue.dispatch(ctx, UniqueTestJob{ key: key + '-other' })! != ''
	c.assert_database_count('jobs', 2)
}

fn test_the_lock_goes_when_the_job_succeeds() {
	c := unique_client([])
	ctx := c.context()
	key := unique_key_for('succeeds')
	queue.dispatch(ctx, UniqueTestJob{ key: key })!
	c.command('queue:work --stop-when-empty').assert_successful()
	assert unique_runs_of(key) == ['handled']
	assert lock_free(ctx, key)
	assert queue.dispatch(ctx, UniqueTestJob{ key: key })! != ''
}

fn test_the_lock_goes_when_the_job_fails_for_good() {
	c := unique_client([])
	ctx := c.context()
	key := unique_key_for('fails')
	queue.dispatch(ctx, UniqueTestJob{ key: key, fail: true })!
	c.command('queue:work --stop-when-empty').assert_successful()
	assert unique_runs_of(key) == ['handled']
	assert lock_free(ctx, key)
}

fn test_the_lock_goes_when_a_sync_job_fails() {
	c := new(laravel.Options{
		root: '/nonexistent-laravel-root'
		jobs: [queue.job[UniqueTestJob]()]
		env:  {
			'APP_ENV':          'testing'
			'QUEUE_CONNECTION': 'sync'
		}
	})
	ctx := c.context()
	key := unique_key_for('sync')
	queue.dispatch(ctx, UniqueTestJob{ key: key, fail: true }) or {
		assert err.msg() == 'the job failed'
	}
	assert unique_runs_of(key) == ['handled']
	assert lock_free(ctx, key)
}

fn test_the_lock_stays_while_the_job_retries() {
	c := unique_client([])
	ctx := c.context()
	key := unique_key_for('retries')
	queue.dispatch(ctx, UniqueTestJob{ key: key, fail: true, tries: 2 })!
	c.command('queue:work --max-jobs=1').assert_successful()
	assert unique_runs_of(key) == ['handled']
	assert !lock_free(ctx, key)
	c.command('queue:work --stop-when-empty').assert_successful()
	assert unique_runs_of(key) == ['handled', 'handled']
	assert lock_free(ctx, key)
}

fn test_the_lock_stays_while_the_job_is_released() {
	c := unique_client([])
	ctx := c.context()
	key := unique_key_for('released')
	queue.dispatch(ctx, UniqueTestJob{ key: key, release: true, tries: 2 })!
	c.command('queue:work --max-jobs=1').assert_successful()
	assert unique_runs_of(key) == ['handled']
	assert !lock_free(ctx, key)
	c.command('queue:work --stop-when-empty').assert_successful()
	assert unique_runs_of(key) == ['handled', 'handled']
	assert lock_free(ctx, key)
}

fn test_the_lock_can_go_as_the_job_starts() {
	c := unique_client([])
	ctx := c.context()
	key := unique_key_for('until')
	queue.dispatch(ctx, UniqueTestJob{ key: key, until: true, fail: true, tries: 2 })!
	assert !lock_free(ctx, key)
	c.command('queue:work --max-jobs=1').assert_successful()
	assert unique_runs_of(key) == ['handled']

	// The lock went as the job started, so another dispatch takes it, and
	// the retry doesn't give back that dispatch's lock.
	later := cache.from(ctx).lock(unique_lock_key(key), time.minute)
	assert later.acquire(ctx)!
	c.command('queue:work --stop-when-empty').assert_successful()
	assert unique_runs_of(key) == ['handled', 'handled']
	assert !lock_free(ctx, key)
	_ := later.release(ctx)!
}

fn test_a_unique_job_keeps_its_lock_in_the_store_it_names() {
	c := unique_client([])
	ctx := c.context()
	key := unique_key_for('via')
	queue.dispatch(ctx, UniqueTestJob{ key: key, via: 'memory', unique: 'minute' })!
	assert lock_free(ctx, key), 'the lock is in the default store, want it in memory'
	memory := cache.named_store(ctx, 'memory')!
	assert !(memory.lock(unique_lock_key(key), time.second).acquire(ctx)!)
	assert queue.dispatch(ctx, UniqueTestJob{ key: key, via: 'memory', unique: 'minute' })! == ''
}

fn test_a_unique_job_in_a_transaction_takes_its_lock_when_it_commits() {
	c := unique_client([])
	ctx := c.context()
	key := unique_key_for('transaction')
	db.transaction(ctx, fn [key] (tx context.Context) ! {
		queue.dispatch(tx, UniqueTestJob{ key: key })!
		assert lock_free(tx, key)
		return error('rolled back')
	}) or { assert err.msg() == 'rolled back' }
	assert lock_free(ctx, key), 'a rolled back dispatch left its lock'
	c.assert_database_count('jobs', 0)
}

fn test_the_fake_skips_a_unique_job_whose_lock_is_held() {
	c := unique_client([])
	ctx := c.context()
	fake := queuetest.new(ctx, queuetest.Options{})
	key := unique_key_for('fake')
	queue.dispatch(ctx, UniqueTestJob{ key: key })!
	queue.dispatch(ctx, UniqueTestJob{ key: key })!
	assert fake.pushed[UniqueTestJob]().len == 1
}

// UniqueDebouncedJob is both, which isn't allowed.
struct UniqueDebouncedJob {
	key string
}

fn (j UniqueDebouncedJob) unique_id() string {
	return j.key
}

fn (j UniqueDebouncedJob) job_options() queue.Options {
	return queue.Options{
		debounce_for: time.second
	}
}

fn (j UniqueDebouncedJob) handle(_ context.Context) ! {}

fn test_a_job_cant_be_debounced_and_unique() {
	c := unique_client([])
	queue.dispatch(c.context(), UniqueDebouncedJob{ key: 'a' }) or {
		assert err.msg() == "queue: laraveltest.UniqueDebouncedJob is debounced and unique, and a job can't be both"
		return
	}
	assert false, 'a debounced unique job was dispatched'
}
