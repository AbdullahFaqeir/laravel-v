// The Go port's schedule run_test.go. Go runs these on a fake clock; here
// the application's clock picks each run's minute, a few seconds before
// it ends, and the work sleeps for real, in milliseconds.
module schedule

import context
import sync
import time
import laravel.cache
import laravel.date
import laravel.event
import laravel.log
import laravel.tracing
import os

@[heap]
struct Recorder {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	lines []string
}

fn (mut r Recorder) add(line string) {
	r.mu.lock()
	r.lines << line
	r.mu.unlock()
}

fn (mut r Recorder) all() []string {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.lines.clone()
}

@[heap]
struct Logs {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	text string
}

fn (mut l Logs) write(buf []u8) !int {
	l.mu.lock()
	l.text += buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn new_schedule(store cache.Store, events &event.Dispatcher, logs &Logs) &Schedule {
	return new(Config{
		cache:       cache.new(store, '')
		events:      events
		logger:      log.new(log.new_context_handler(log.new_text_handler(logs)))
		environment: 'production'
	})
}

fn plain_schedule() &Schedule {
	return new_schedule(cache.new_memory_store(), unsafe { nil }, &Logs{})
}

// at_minute is a context whose clock reads seconds before the end of a
// minute, in UTC.
fn at_minute(which string, left int) context.Context {
	minute := time.parse(which + ':00') or { panic(err) }
	mut clock := date.new_clock()
	clock.stop_at(time.unix(minute.unix() + 60 - left))
	return date.with_clock(context.background(), clock)
}

fn noting(mut r Recorder, line string) fn (ctx context.Context) ! {
	return fn [mut r, line] (_ context.Context) ! {
		r.add(line)
	}
}

fn test_due_tasks_run_and_others_dont() {
	mut ran := &Recorder{}
	mut s := plain_schedule()
	s.call('daily', noting(mut ran, 'daily')).daily()
	s.call('hourly', noting(mut ran, 'hourly')).hourly()
	s.call('staging', noting(mut ran, 'staging')).environments('staging')
	s.call('evening', noting(mut ran, 'evening')).daily_at('18:00')
	s.call('window', noting(mut ran, 'window')).between('23:00', '04:00')
	s.call('unless', noting(mut ran, 'unless')).unless_between('23:00', '04:00')
	assert s.check().len == 0
	due := s.run(at_minute('2026-10-06 00:00', 1), unsafe { nil })!
	mut got := ran.all()
	got.sort()
	assert due == 4 && got == ['daily', 'hourly', 'window'], 'ran ${got} of ${due} due'
}

fn test_tasks_use_utc_through_daylight_saving_transitions() {
	mut ran := &Recorder{}
	mut s := plain_schedule()
	s.call('spring', noting(mut ran, 'spring')).daily_at('02:30').between('02:00', '03:00')
	s.call('fall', noting(mut ran, 'fall')).daily_at('01:30').between('01:00', '02:00')
	for minute in ['2026-03-08 02:30', '2026-03-08 08:30', '2026-11-01 01:30', '2026-11-01 06:30',
		'2026-11-01 07:30'] {
		s.run(at_minute(minute, 1), unsafe { nil })!
	}
	assert ran.all() == ['spring', 'fall']
}

fn test_sub_minute_tasks_repeat_within_the_minute() {
	mut ran := &Recorder{}
	mut s := plain_schedule()
	s.call('tick', noting(mut ran, 'tick')).every_second()
	started := time.now()
	s.run(at_minute('2026-10-06 12:00', 2), unsafe { nil })!
	// Two seconds are left in the minute: the task runs at once and a
	// second later.
	assert ran.all() == ['tick', 'tick']
	assert time.since(started) < 2500 * time.millisecond
}

fn test_run_stops_starting_repeats_when_its_context_ends() {
	mut ran := &Recorder{}
	mut s := plain_schedule()
	s.call('tick', noting(mut ran, 'tick')).every_second()
	mut parent := at_minute('2026-10-06 12:00', 10)
	ctx, cancel := context.with_timeout(mut parent, 1500 * time.millisecond)
	defer {
		cancel()
	}
	s.run(ctx, unsafe { nil })!
	assert ran.all() == ['tick', 'tick']
}

fn test_interrupt_stops_the_repeats_of_runs_in_progress_and_not_of_later_runs() {
	mut ran := &Recorder{}
	store := cache.new_memory_store()
	mut s := new_schedule(store, unsafe { nil }, &Logs{})
	s.call('tick', noting(mut ran, 'tick')).every_second()
	deploy := new_schedule(store, unsafe { nil }, &Logs{})
	spawn fn [deploy] () {
		time.sleep(1500 * time.millisecond)
		deploy.interrupt(context.background()) or { panic(err) }
	}()
	s.run(at_minute('2026-10-06 12:00', 10), unsafe { nil })!
	assert ran.all() == ['tick', 'tick'], 'the interrupt stops the repeats: ${ran.all()}'

	ran.lines = []
	s.run(at_minute('2026-10-06 12:01', 2), unsafe { nil })!
	assert ran.all() == ['tick', 'tick'], 'a later run repeats again: ${ran.all()}'
}

fn test_blocking_tasks_hold_back_the_tasks_after_them() {
	mut ran := &Recorder{}
	step := fn [mut ran] (name string, d time.Duration) fn (ctx context.Context) ! {
		return fn [mut ran, name, d] (_ context.Context) ! {
			time.sleep(d)
			ran.add(name)
		}
	}
	mut s := plain_schedule()
	s.call('report', step('report', 300 * time.millisecond))
	s.call('reconcile', step('reconcile', 200 * time.millisecond)).blocking()
	s.call('statements', step('statements', 0))
	s.run(at_minute('2026-10-06 12:00', 1), unsafe { nil })!
	assert ran.all() == ['reconcile', 'statements', 'report']
}

fn test_without_overlapping_skips_while_an_earlier_run_holds_the_lock() {
	store := cache.new_memory_store()
	mut ran := &Recorder{}
	mut skipped := &Recorder{}
	events := event.new([
		event.listen(fn [mut skipped] (_ context.Context, e TaskSkipped) ! {
			skipped.add(e.task.name)
		}),
	])
	mut s := new_schedule(store, events, &Logs{})
	s.call('import', fn [mut ran] (ctx context.Context) ! {
		ran.add(date.now(ctx).format_ss())
		time.sleep(300 * time.millisecond)
	}).without_overlapping()
	mut first := &sync.WaitGroup{}
	first.add(1)
	spawn fn [mut s, mut first] () {
		s.run(at_minute('2026-10-06 12:00', 1), unsafe { nil }) or {}
		first.done()
	}()
	time.sleep(100 * time.millisecond)
	s.run(at_minute('2026-10-06 12:01', 1), unsafe { nil })!
	first.wait()
	s.run(at_minute('2026-10-06 12:02', 1), unsafe { nil })!
	assert ran.all() == ['2026-10-06 12:00:59', '2026-10-06 12:02:59']
	assert skipped.all() == ['import']
}

fn test_on_one_runner_runs_on_the_first_server_only() {
	store := cache.new_memory_store()
	mut ran := &Recorder{}
	server := fn [store, mut ran] (name string) &Schedule {
		mut s := new_schedule(store, unsafe { nil }, &Logs{})
		s.call('report', noting(mut ran, name)).every_second().on_one_runner()
		return s
	}
	mut a, mut b := server('a'), server('b')
	ctx := at_minute('2026-10-06 12:00', 2)
	mut both := &sync.WaitGroup{}
	both.add(2)
	spawn fn [mut a, ctx, mut both] () {
		a.run(ctx, unsafe { nil }) or {}
		both.done()
	}()
	spawn fn [mut b, ctx, mut both] () {
		time.sleep(200 * time.millisecond)
		b.run(ctx, unsafe { nil }) or {}
		both.done()
	}()
	both.wait()
	assert ran.all() == ['a', 'a'], "a won the minute, so its repeats run, and b's don't: ${ran.all()}"
}

fn test_use_cache_shares_the_locks_of_servers_with_caches_of_their_own() {
	shared := cache.new(cache.new_memory_store(), '')
	mut ran := &Recorder{}
	server := fn [shared, mut ran] (name string) &Schedule {
		mut s := plain_schedule()
		s.call('report', noting(mut ran, name)).on_one_runner()
		s.use_cache(shared)
		return s
	}
	mut a, mut b := server('a'), server('b')
	ctx := at_minute('2026-10-06 12:00', 1)
	a.run(ctx, unsafe { nil })!
	b.run(ctx, unsafe { nil })!
	assert ran.all() == ['a']
}

fn test_checks_and_hooks_run_around_the_task() {
	mut ran := &Recorder{}
	mut logs := &Logs{}
	events := event.new([
		event.listen(fn [mut ran] (_ context.Context, e TaskStarting) ! {
			ran.add('starting:' + e.task.name)
		}),
		event.listen(fn [mut ran] (_ context.Context, e TaskFinished) ! {
			ran.add('finished:' + e.result.task.name)
		}),
		event.listen(fn [mut ran] (_ context.Context, e TaskFailed) ! {
			ran.add('failed:' + e.result.task.name)
		}),
		event.listen(fn [mut ran] (_ context.Context, e TaskSkipped) ! {
			ran.add('skipped:' + e.task.name)
		}),
	])
	mut s := new_schedule(cache.new_memory_store(), events, logs)
	s.call('send', fn [mut ran] (_ context.Context) ! {
		ran.add('send')
		return error('the mail server refused')
	}).when(fn (_ context.Context) !bool {
		return true
	}).before(fn [mut ran] (_ context.Context) ! {
		ran.add('before')
	}).on_success(fn [mut ran] (_ context.Context, _ Result) ! {
		ran.add('success')
	}).on_failure(fn [mut ran] (_ context.Context, r Result) ! {
		failure := r.err or { error('') }
		ran.add('failure:' + failure.msg())
	}).after(fn (_ context.Context, _ Result) ! {
		panic('the hook broke')
	}).blocking()
	s.call('christmas', noting(mut ran, 'christmas')).skip(fn (_ context.Context) !bool {
		return true
	})
	if _ := s.run(at_minute('2026-10-06 12:00', 1), unsafe { nil }) {
		assert false, 'run succeeded with a failed task'
	}
	assert ran.all() == ['starting:send', 'before', 'send', 'failure:the mail server refused',
		'finished:send', 'failed:send', 'skipped:christmas']
	for line in ['the mail server refused', 'panic: the hook broke', 'task=send'] {
		assert logs.text.contains(line), "the log doesn't say ${line}:\n${logs.text}"
	}
}

fn test_tasks_that_cant_run() {
	mut s := plain_schedule()
	s.config.commands = ['emails:send', 'schedule:run']
	work := fn (_ context.Context) ! {}
	s.call('', work)
	s.call('a', work).at('25:00')
	s.call('b', work).cron('* * *')
	s.call('d', work).send_output_to('storage/logs/d.log')
	s.command('posts:prune')
	s.command('schedule:run')
	s.command("emails:send 'unclosed")
	s.call('e', work).between('08:00', 'nine')
	s.command('emails:send Taylor --force').weekdays().at('08:00')
	problems := s.check().join('\n')
	for want in ['the task : a function needs a name', 'the task a: the time "25:00" isn\'t a time of day',
		'the task b: the cron expression "* * *" needs five fields',
		'the task d: only commands, programs, and shell commands have output',
		'the task posts:prune: the application has no command named posts:prune',
		"the task schedule:run: the scheduler's commands can't be scheduled",
		'has an unmatched quote or escape', 'the task e: the time "nine"'] {
		assert problems.contains(want), 'check returned ${problems}, want ${want}'
	}
	assert !problems.contains('Taylor'), 'check rejected a valid command:\n${problems}'
}

fn test_command_lines_split_as_a_shell_splits_them() {
	mut s := plain_schedule()
	task := s.command('slack:post \'#deploys\' "It\'s out" --by=Taylor\\ Otwell # a comment', r'$HOME',
		'a b')
	assert task.command == 'slack:post'
	assert task.args == ['#deploys', "It's out", '--by=Taylor Otwell', r'$HOME', 'a b']
}

fn test_list_checks_overlap_locks_without_taking_them() {
	mut s := plain_schedule()
	task := s.call('import', fn (_ context.Context) ! {}).without_overlapping()
	mut listed := s.list(context.background(), time.now())!
	assert !listed[0].locked
	held := s.config.cache.lock(task.overlap_key(), time.minute)
	assert held.acquire(context.background())!
	listed = s.list(context.background(), time.now())!
	assert listed[0].locked
}

struct Digest {
	plan string
}

fn (d Digest) handle(ctx context.Context) ! {}

fn test_clear_locks_releases_distinct_locks_that_share_a_name() {
	mut s := plain_schedule()
	daily := job(mut s, Digest{'pro'}).daily().without_overlapping()
	hourly := job(mut s, Digest{'free'}).hourly().without_overlapping()
	for task in [daily, hourly] {
		assert s.config.cache.lock(task.overlap_key(), time.minute).acquire(context.background())!
	}
	cleared := s.clear_locks(context.background())!
	assert cleared.len == 2
	for task in [daily, hourly] {
		assert !s.locked(context.background(), task)!
	}
}

fn test_commands_programs_and_shell_commands_write_their_output() {
	dir := '/tmp/lv_schedule_${time.now().unix_nano()}'
	mut s := new(Config{
		cache:       cache.new(cache.new_memory_store(), '')
		logger:      log.new(log.new_text_handler(&Logs{}))
		environment: 'production'
		base_path:   '/tmp'
		commands:    ['emails:send']
		run_command: fn (_ context.Context, args []string) !CommandOutput {
			return CommandOutput{3, 'ran ${args}\n'}
		}
	})
	s.exec('echo', 'a b', "it's").send_output_to(dir + '.program')
	s.shell('echo one; echo two >&2').append_output_to(dir + '.shell')
	s.command('emails:send --force').send_output_to(dir + '.command')
	mut results := &Recorder{}
	if _ := s.run(at_minute('2026-10-06 12:00', 1), fn [mut results] (r Result) {
		results.add('${r.task.name}=${r.exit_code}')
	})
	{
		assert false, 'the failed command made no error'
	}
	mut got := results.all()
	got.sort()
	assert got == ["echo 'a b' 'it'\\''s'=0", 'echo one; echo two >&2=0', 'emails:send --force=3']
	assert os_read(dir + '.program') == "a b it's\n"
	assert os_read(dir + '.shell') == 'one\ntwo\n'
	assert os_read(dir + '.command') == "ran ['emails:send', '--force']\n"
}

fn os_read(path string) string {
	return os.read_file(path) or { '' }
}

// The Go port's TestTasksStartTracesOfTheirOwnWithoutARunSpan: under
// schedule:work, which is long-running, the runs have the tracer but no
// span, so each task starts a trace of its own, and a shell task's
// program sees its span in TRACEPARENT.
fn test_tasks_start_traces_of_their_own_without_a_run_span() {
	mut exporter := tracing.new_memory_exporter()
	output := '/tmp/lv_schedule_traceparent_${time.now().unix_nano()}'
	mut s := plain_schedule()
	s.call('prune', fn (_ context.Context) ! {}).every_minute()
	s.shell('printf %s "$TRACEPARENT"').every_minute().send_output_to(output)

	ctx := tracing.with_tracer(at_minute('2026-10-06 12:00', 1), tracing.Tracer(tracing.with_syncer(exporter)))
	s.run(ctx, fn (_ Result) {})!

	spans := exporter.spans()
	prune := spans.filter(it.name == 'prune')
	shell := spans.filter(it.name == 'printf %s "$TRACEPARENT"')
	assert prune.len == 1 && shell.len == 1, 'got spans ${spans.map(it.name)}, want one for each task'
	assert !prune[0].parent.is_valid(), "prune's parent is ${prune[0].parent.span_id}, want it to start a trace"
	want := '00-${shell[0].context.trace_id}-${shell[0].context.span_id}-01'
	assert os_read(output) == want, 'the shell task saw TRACEPARENT ${os_read(output)}'
}
