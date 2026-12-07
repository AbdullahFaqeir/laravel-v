// The scheduler in an application, as the Go port's schedule_test.go
// checks it: schedule:run, schedule:list, schedule:clear-cache and
// schedule:work, a package's tasks, and scheduled jobs.
module laraveltest

import context
import os
import time
import x.json2
import laravel
import laravel.config
import laravel.console
import laravel.queue
import laravel.queuetest
import laravel.schedule

struct ReportsCommand {}

fn (c ReportsCommand) name() string {
	return 'reports:generate'
}

fn (c ReportsCommand) description() string {
	return 'Generate the reports'
}

fn (c ReportsCommand) run(ctx context.Context, mut con console.Console) ! {
	con.line('generated ${con.args.join(',')}')
}

fn reports_package() laravel.ServiceProvider {
	return laravel.ServiceProvider{
		name:     'reports'
		register: fn (mut app laravel.Registrar) {
			app.commands(console.Command(ReportsCommand{}))
			app.schedule(fn (mut s schedule.Schedule) {
				s.command('reports:generate').daily_at('06:00')
			})
		}
	}
}

struct SendEmails {}

fn (c SendEmails) name() string {
	return 'emails:send'
}

fn (c SendEmails) description() string {
	return 'Send the emails'
}

fn (c SendEmails) arguments() []console.Argument {
	return [console.Argument{
		name: 'USER'
		many: true
	}]
}

fn (c SendEmails) run(ctx context.Context, mut con console.Console) ! {
	con.line('sent to ${con.args.join(' and ')}')
}

struct DigestJob {
	week int
	dir  string
}

fn (j DigestJob) handle(ctx context.Context) ! {
	os.write_file(os.join_path(j.dir, 'digest'), '${j.week}')!
}

fn schedule_dir() string {
	dir := os.join_path(os.temp_dir(), 'lv_schedule_${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn scheduled_app(root string, define fn (mut s schedule.Schedule)) &Client {
	return new(laravel.Options{
		root:      root
		providers: [reports_package()]
		jobs:      [queue.job[DigestJob]()]
		commands:  [console.Command(SendEmails{})]
		schedule:  define
		env:       {
			'APP_ENV':          'testing'
			'QUEUE_CONNECTION': 'sync'
		}
	}, Setup{})
}

fn utc_time(text string) time.Time {
	return time.parse(text) or { panic(err) }
}

fn test_schedule_run_runs_the_due_tasks() {
	dir := schedule_dir()
	defer {
		os.rmdir_all(dir) or {}
	}
	c := scheduled_app(dir, fn [dir] (mut s schedule.Schedule) {
		s.command('emails:send Taylor', 'Abigail Otwell').daily_at('06:00').send_output_to('emails.log')
		schedule.job(mut s, DigestJob{ week: 41, dir: dir }).daily_at('06:00')
		s.call('never', fn (_ context.Context) ! {
			panic("a task that isn't due ran")
		}).hourly_at(30)
	})
	c.travel_to(utc_time('2026-10-06 06:00:59'))
	result := c.command('schedule:run').assert_successful()
	for line in ['reports:generate', "emails:send Taylor 'Abigail Otwell'", 'laraveltest.DigestJob'] {
		assert result.stderr.contains(line), "schedule:run didn't report ${line}:\n${result.stderr}"
	}
	assert os.read_file(os.join_path(dir, 'digest'))! == '41'
	assert os.read_file(os.join_path(dir, 'emails.log'))! == 'sent to Taylor and Abigail Otwell\n'
}

fn test_schedule_run_fails_when_a_task_fails() {
	dir := schedule_dir()
	defer {
		os.rmdir_all(dir) or {}
	}
	c := scheduled_app(dir, fn (mut s schedule.Schedule) {
		s.shell('exit 3')
	})
	result := c.command('schedule:run').assert_failed()
	assert result.stderr.contains('exit 3 failed') && result.stderr.contains('the process exited with status 3'), result.stderr
}

fn test_schedule_list_shows_each_tasks_next_run() {
	dir := schedule_dir()
	defer {
		os.rmdir_all(dir) or {}
	}
	c := scheduled_app(dir, fn (mut s schedule.Schedule) {
		s.call('prune-users', fn (_ context.Context) ! {}).every_ten_seconds().on_one_runner().environments('production')
		s.exec('node', 'scripts/report.js').weekly_on(1, '08:00')
	})
	// a Tuesday
	c.travel_to(utc_time('2026-10-06 05:59:30'))
	listed := c.command('schedule:list').assert_successful()
	assert listed.stdout == '' +
		'Task                    Schedule   Repeat  Next run (UTC)\n' +
		'reports:generate        0 6 * * *          2026-10-06 06:00:00\n' +
		'prune-users             * * * * *  10s     2026-10-06 05:59:40\n' +
		'node scripts/report.js  0 8 * * 1          2026-10-12 08:00:00\n', listed.stdout

	json := c.command('schedule:list --json').assert_successful()
	assert json.stdout == '[{"expression":"0 6 * * *","command":"app reports:generate","description":null,"next_due_date":"2026-10-06 06:00:00 +00:00","next_due_date_human":"30 seconds from now","timezone":"UTC","has_mutex":false,"repeat_seconds":null,"environments":[],"on_one_server":false},' +
		'{"expression":"* * * * *","command":"prune-users","description":"prune-users","next_due_date":"2026-10-06 05:59:40 +00:00","next_due_date_human":"10 seconds from now","timezone":"UTC","has_mutex":false,"repeat_seconds":10,"environments":["production"],"on_one_server":true},' +
		'{"expression":"0 8 * * 1","command":"node \'scripts/report.js\'","description":null,"next_due_date":"2026-10-12 08:00:00 +00:00","next_due_date_human":"6 days from now","timezone":"UTC","has_mutex":false,"repeat_seconds":null,"environments":[],"on_one_server":false}]\n', json.stdout
}

struct NextRow {
	next  string @[json: 'next_due_date']
	human string @[json: 'next_due_date_human']
}

fn test_schedule_list_handles_calendar_and_repeat_boundaries() {
	dir := schedule_dir()
	defer {
		os.rmdir_all(dir) or {}
	}
	c := scheduled_app(dir, fn (mut s schedule.Schedule) {
		s.shell('report').cron('0 6 5 * *')
		s.shell('heartbeat').every_ten_seconds().cron('0 7 * * *')
	})
	c.travel_to(time.unix_nanosecond(utc_time('2026-01-05 07:00:59').unix(), 900_000_000))
	out := c.command('schedule:list --json').assert_successful().stdout
	rows := json2.decode[[]NextRow](out)!
	assert rows.len == 3 && rows[1].next == '2026-02-05 06:00:00 +00:00'
		&& rows[1].human == '4 weeks from now' && rows[2].next == '2026-01-05 07:01:00 +00:00'
		&& rows[2].human == '0 seconds from now', out
}

fn test_a_task_that_cant_run_stops_the_application() {
	problem := schedule_problem(laravel.Options{
		root:     '/nonexistent-laravel-root'
		schedule: fn (mut s schedule.Schedule) {
			s.command('posts:prune').daily()
		}
	})
	assert problem.contains('the application has no command named posts:prune'), problem
	other := schedule_problem(laravel.Options{
		root:     '/nonexistent-laravel-root'
		schedule: fn (mut s schedule.Schedule) {
			s.call('not-a-job', fn (_ context.Context) ! {}).on_queue('emails')
		}
	})
	assert other.contains('schedule.job'), other
}

fn schedule_problem(opts laravel.Options) string {
	try_new(opts, Setup{}) or { return err.msg() }
	return ''
}

fn test_schedule_list_formats_each_task_kind_without_heuristics() {
	dir := schedule_dir()
	defer {
		os.rmdir_all(dir) or {}
	}
	c := scheduled_app(dir, fn (mut s schedule.Schedule) {
		s.command('migrate').daily()
		s.shell('foo:bar').daily()
		s.exec('printf', '%s', "O'Neil").daily()
	})
	out := c.command('schedule:list --json').assert_successful().stdout
	rows := json2.decode[[]map[string]json2.Any](out)!
	commands := rows.map((it['command'] or { json2.Any('') }).str())
	assert commands == ['app reports:generate', 'app migrate', 'foo:bar', "printf '%s' 'O'\\''Neil'"], out
}

fn test_a_scheduled_job_goes_to_its_queue_and_connection() {
	dir := schedule_dir()
	defer {
		os.rmdir_all(dir) or {}
	}
	c := new(laravel.Options{
		root:      dir
		jobs:      [queue.job[DigestJob]()]
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.queue.connections['secondary'] = config.QueueConnection{
				driver: 'sync'
				queue:  'default'
			}
		}
		schedule:  fn [dir] (mut s schedule.Schedule) {
			schedule.job(mut s, DigestJob{ week: 9, dir: dir }).on_connection('secondary').on_queue('emails').daily_at('06:00')
		}
		env:       {
			'APP_ENV':          'local'
			'QUEUE_CONNECTION': 'sync'
		}
	}, Setup{})
	fake := queuetest.new(c.context())
	c.travel_to(utc_time('2026-10-06 06:00:59'))
	c.command('schedule:run').assert_successful()
	fake.assert_pushed_matching(fn (j queuetest.Job[DigestJob]) bool {
		return j.connection == 'secondary' && j.queue == 'emails'
	})
}

fn test_schedule_clear_cache_releases_overlap_locks() {
	dir := schedule_dir()
	defer {
		os.rmdir_all(dir) or {}
	}
	c := scheduled_app(dir, fn (mut s schedule.Schedule) {
		s.call('import', fn (_ context.Context) ! {
			time.sleep(500 * time.millisecond)
		}).without_overlapping()
	})
	c.travel_to(utc_time('2026-10-06 06:00:59'))
	spawn fn [c] () {
		c.command('schedule:run')
	}()
	time.sleep(150 * time.millisecond)
	listed := c.command('schedule:list').stdout
	cleared := c.command('schedule:clear-cache').stderr
	assert listed.contains('import [locked]'), listed
	assert cleared.contains('Overlap lock cleared for `import`.'), cleared
	time.sleep(500 * time.millisecond)
	assert c.command('schedule:clear-cache').stderr.contains('No overlap locks found.')
}
