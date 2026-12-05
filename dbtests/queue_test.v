// The queue's database driver on every database, as the Go port's
// TestTheDatabaseDriverKeepsTheDriverContract and its worker tests check
// it.
module main

import context
import os
import sync
import time
import laravel
import laravel.db
import laravel.db.mysql
import laravel.db.postgres
import laravel.db.sqlite
import laravel.laraveltest
import laravel.queue
import laravel.queuetest

struct QueueDatabase {
	name string
	url  string
}

fn queue_databases() []QueueDatabase {
	return [QueueDatabase{'sqlite', 'sqlite::memory:'},
		QueueDatabase{'postgres', os.getenv('LARAVEL_TEST_POSTGRES_URL')},
		QueueDatabase{'mysql', os.getenv('LARAVEL_TEST_MYSQL_URL')},
		QueueDatabase{'mariadb', os.getenv('LARAVEL_TEST_MARIADB_URL')}]
}

fn open_queue_database(url string) !context.Context {
	database := db.open(
		drivers:     [sqlite.driver, postgres.driver, mysql.driver]
		connections: {
			'default': db.Connection{
				url: url
			}
		}
	)!
	ctx := db.with_database(context.background(), database)
	db.exec(ctx, 'drop table if exists jobs')!
	db.exec(ctx, 'drop table if exists failed_jobs')!
	queue.create_tables(ctx)!
	return ctx
}

fn test_the_database_driver_keeps_the_driver_contract() {
	for d in queue_databases() {
		if d.url == '' {
			continue
		}
		ctx := open_queue_database(d.url) or { panic('${d.name}: ${err.msg()}') }
		queuetest.test_driver(ctx, queue.new_database_driver('', 'jobs'), false) or {
			panic('${d.name}: ${err.msg()}')
		}
	}
}

// Ledger records what the jobs ran.
@[heap]
struct Ledger {
mut:
	mu  &sync.Mutex = sync.new_mutex()
	ran map[string][]string
}

const ledger = &Ledger{}

fn record(key string, what string) int {
	mut l := ledger
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	mut list := l.ran[key] or { []string{} }
	list << what
	l.ran[key] = list
	return list.filter(it == what).len
}

fn recorded(key string) []string {
	mut l := ledger
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return (l.ran[key] or { []string{} }).clone()
}

struct LedgerJob {
	key  string
	note string
	fail int
}

fn (j LedgerJob) job_options() queue.Options {
	return queue.Options{
		tries: 3
	}
}

fn (j LedgerJob) handle(ctx context.Context) ! {
	if record(j.key, j.note) <= j.fail {
		return error('the service timed out')
	}
}

fn queue_app(url string) &laraveltest.Client {
	return laraveltest.new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver, postgres.driver, mysql.driver]
		jobs:       [queue.job[LedgerJob]()]
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		env:        {
			'APP_ENV':          'testing'
			'DATABASE_URL':     url
			'QUEUE_CONNECTION': 'database'
		}
	}, refresh_database: true)
}

fn test_the_worker_runs_retries_and_fails_jobs_on_every_database() {
	for d in queue_databases() {
		if d.url == '' {
			continue
		}
		c := queue_app(d.url)
		key := '${d.name}-${time.now().unix_nano()}'
		queue.bulk(c.context(), [LedgerJob{
			key:  key
			note: 'a'
		}, LedgerJob{
			key:  key
			note: 'b'
		}, LedgerJob{
			key:  key
			note: 'c'
		}])!
		c.command('queue:work --stop-when-empty').assert_successful()
		assert recorded(key) == ['a', 'b', 'c'], '${d.name}: ran ${recorded(key)}'
		c.assert_database_count('jobs', 0)

		failing := key + '-failing'
		id := queue.dispatch(c.context(), LedgerJob{
			key:  failing
			note: 'ran'
			fail: 5
		})!
		c.command('queue:work --stop-when-empty').assert_successful().assert_error_output_contains('LedgerJob failed')
		assert recorded(failing).len == 3, '${d.name}: ran ${recorded(failing)}'
		c.assert_database_has('failed_jobs', {
			'job_id': db.Value(id)
			'error':  db.Value('the service timed out')
		})
		c.command('queue:retry ${id}').assert_successful()
		c.command('queue:work --stop-when-empty').assert_successful()
		assert recorded(failing).len == 6, '${d.name}: ran ${recorded(failing)} after the retry'
	}
}

fn test_each_job_runs_once_when_workers_race_on_every_database() {
	for d in queue_databases() {
		if d.url == '' || d.name == 'sqlite' {
			continue
		}
		c := queue_app(d.url)
		key := '${d.name}-race-${time.now().unix_nano()}'
		mut jobs := []LedgerJob{}
		for i in 0 .. 30 {
			jobs << LedgerJob{
				key:  key
				note: i.str()
			}
		}
		queue.bulk(c.context(), jobs)!
		mut workers := []thread{}
		for _ in 0 .. 3 {
			workers << spawn fn [c] () {
				c.command('queue:work --stop-when-empty --concurrency=3').assert_successful()
			}()
		}
		workers.wait()
		mut got := recorded(key)
		got.sort()
		mut want := []string{}
		for i in 0 .. 30 {
			want << i.str()
		}
		want.sort()
		assert got == want, '${d.name}: the workers ran ${got}, want each job once'
	}
}
