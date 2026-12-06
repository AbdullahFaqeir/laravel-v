// Phase 5's gate: queued jobs survive a restart. One application queues
// jobs and stops; another, on the same database or Redis, runs them.
module laraveltest

import context
import os
import sync
import time
import laravel
import laravel.db
import laravel.db.sqlite
import laravel.queue

struct SurvivorJob {
	key  string
	note string
}

struct SurvivorNotes {
mut:
	mu    sync.Mutex
	notes map[string][]string
}

const survivor_notes = &SurvivorNotes{}

fn (j SurvivorJob) handle(_ context.Context) ! {
	mut n := survivor_notes
	n.mu.lock()
	n.notes[j.key] << j.note
	n.mu.unlock()
}

fn survivors(key string) []string {
	mut n := survivor_notes
	n.mu.lock()
	defer {
		n.mu.unlock()
	}
	return (n.notes[key] or { []string{} }).clone()
}

fn survivor_options(env map[string]string) laravel.Options {
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		jobs:       [queue.job[SurvivorJob]()]
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		env:        env
	}
}

fn test_queued_jobs_survive_a_restart_on_the_database_queue() {
	dir := os.join_path(os.temp_dir(), 'restart_${os.getpid()}_${time.now().unix_nano()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	env := {
		'APP_ENV':          'local'
		'DATABASE_URL':     'sqlite://' + os.join_path(dir, 'app.sqlite')
		'QUEUE_CONNECTION': 'database'
	}
	key := 'restart-db-${time.now().unix_nano()}'

	first := new(survivor_options(env))
	first.command('migrate --force').assert_successful()
	queue.dispatch(first.context(), SurvivorJob{key, 'queued before the restart'})!
	queue.on_queue('default').delay(time.second).dispatch(first.context(), SurvivorJob{key, 'delayed'})!
	mut stopped := first.app
	stopped.close()
	assert survivors(key).len == 0

	second := new(survivor_options(env))
	defer {
		mut app := second.app
		app.close()
	}
	time.sleep(1100 * time.millisecond)
	second.command('queue:work --stop-when-empty').assert_successful()
	assert survivors(key) == ['queued before the restart', 'delayed']
}

fn test_queued_jobs_survive_a_restart_on_the_redis_queue() {
	url := os.getenv('LARAVEL_TEST_REDIS_URL')
	if url == '' {
		eprintln('skipped: LARAVEL_TEST_REDIS_URL is not set')
		return
	}
	key := 'restart-redis-${time.now().unix_nano()}'
	env := {
		'APP_ENV':          'local'
		'REDIS_URL':        url
		'REDIS_DB':         '9'
		'QUEUE_CONNECTION': 'redis'
		'REDIS_QUEUE':      key
	}
	first := new(laravel.Options{
		...survivor_options(env)
		migrations: []
	})
	queue.dispatch(first.context(), SurvivorJob{key, 'queued before the restart'})!
	mut stopped := first.app
	stopped.close()

	second := new(laravel.Options{
		...survivor_options(env)
		migrations: []
	})
	defer {
		mut app := second.app
		app.close()
	}
	second.command('queue:work --stop-when-empty').assert_successful()
	assert survivors(key) == ['queued before the restart']
}
