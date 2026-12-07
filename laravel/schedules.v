module laravel

import context
import os
import sync
import sync.stdatomic
import time
import laravel.tracing
import laravel.cache
import laravel.feature
import laravel.foundation
import laravel.config
import laravel.console
import laravel.date
import laravel.db
import laravel.jsontext
import laravel.log
import laravel.schedule
import laravel.terminal

// AppHolder lets the schedule's commands reach the application, which is
// made after its schedule.
@[heap]
struct AppHolder {
mut:
	app &Application = unsafe { nil }
}

// build_schedule makes the application's schedule, with the packages'
// tasks and then its own, as the Go port's buildSchedule.
fn build_schedule(cfg &config.Config, c &cache.Cache, logger &log.Logger, root string, commands []string, mut holder AppHolder, packages []ScheduleDefinition, own fn (mut s schedule.Schedule)) &schedule.Schedule {
	mut s := schedule.new(schedule.Config{
		cache:       c
		logger:      logger.in_package('laravel/schedule')
		environment: cfg.app.env
		base_path:   root
		commands:    commands
		run_command: fn [mut holder] (ctx context.Context, args []string) !schedule.CommandOutput {
			return holder.run_scheduled_command(ctx, args)
		}
		unit:        fn (ctx context.Context) context.Context {
			return foundation.with_unit(feature.fresh(cache.with_memos(db.track_writes(ctx))))
		}
	})
	for p in packages {
		define := p.define
		define(mut s)
	}
	if !isnil(own) {
		own(mut s)
	}
	return s
}

// run_scheduled_command runs a console command of the application for a
// scheduled task, without asking questions, and returns what it printed.
// The Go port runs the program again, in a process of its own; this runs
// the command in the scheduler's process.
fn (mut h AppHolder) run_scheduled_command(ctx context.Context, args []string) !schedule.CommandOutput {
	if isnil(h.app) {
		return error("schedule: the application isn't ready to run commands")
	}
	mut words := [args[0], '--no-interaction']
	words << args[1..]
	mut c := console.parse([])
	c.capture()
	// The command's span is the task's child, as the Go port's command
	// continues the task's trace from TRACEPARENT.
	mut code := 0
	h.app.call_line(program_name(), words, mut c, false, tracing.carrier(ctx)) or {
		if printed := printed_error(err) {
			c.error(printed.msg())
		}
		code = exit_code(err)
	}
	return schedule.CommandOutput{
		code:   code
		output: c.output() + c.error_output()
	}
}

fn schedule_builtins() []Builtin {
	return [
		Builtin{'schedule:run', 'Run due scheduled tasks'},
		Builtin{'schedule:work', 'Run the scheduler every minute'},
		Builtin{'schedule:list', 'List scheduled tasks'},
		Builtin{'schedule:clear-cache', 'Clear scheduled task overlap locks'},
		Builtin{'schedule:interrupt', 'Interrupt the current scheduler run'},
	]
}

fn (mut a Application) schedule_command(name string, ctx context.Context, mut c console.Console) int {
	match name {
		'schedule:run' {
			return a.run_schedule(ctx, mut c, false)
		}
		'schedule:work' {
			a.work_schedule(ctx, mut c)
		}
		'schedule:list' {
			a.list_schedule(ctx, mut c) or { return fail_command(mut c, err) }
		}
		'schedule:clear-cache' {
			cleared := a.schedule.clear_locks(ctx) or { return fail_command(mut c, err) }
			for task in cleared {
				c.success('Overlap lock cleared for `${task}`.')
			}
			if cleared.len == 0 {
				c.info('No overlap locks found.')
			}
		}
		'schedule:interrupt' {
			a.interrupt_schedule(ctx, mut c) or { return fail_command(mut c, err) }
		}
		else {}
	}
	return 0
}

// run_schedule runs the due tasks, and prints how each ended.
fn (mut a Application) run_schedule(ctx context.Context, mut c console.Console, quiet_when_idle bool) int {
	mut printing := sync.new_mutex()
	colors := c.stderr_colors()
	due := a.schedule.run(ctx, fn [mut c, mut printing, colors] (result schedule.Result) {
		printing.lock()
		elapsed := terminal.Tone.muted.paint(terminal.elapsed(result.duration), colors)
		if err := result.err {
			c.error('${result.task.name} failed  ${elapsed}\n${err.msg()}')
		} else {
			c.success('${result.task.name}  ${elapsed}')
		}
		printing.unlock()
	}) or {
		return 1
	}
	if due == 0 && !quiet_when_idle {
		c.info('No scheduled tasks are due.')
	}
	return 0
}

// work_schedule runs the scheduler at the start of every minute until the
// process is told to stop.
fn (mut a Application) work_schedule(ctx context.Context, mut c console.Console) {
	c.info('Running scheduled tasks every minute. Press Ctrl+C to stop.')
	mut stop := stdatomic.new_atomic(false)
	stopper := fn [mut stop] (_ os.Signal) {
		stop.store(true)
	}
	if !c.is_captured() {
		os.signal_opt(.int, stopper) or {}
		os.signal_opt(.term, stopper) or {}
	}
	for !stop.load() {
		now := time.now()
		next := time.unix(now.unix() - now.unix() % 60 + 60)
		for time.now() < next && !stop.load() {
			time.sleep(50 * time.millisecond)
		}
		if stop.load() {
			break
		}
		spawn fn [mut a, ctx, mut c] () {
			a.run_schedule(ctx, mut c, true)
		}()
	}
}

// list_schedule prints the tasks, with when each runs next, in UTC.
fn (a &Application) list_schedule(ctx context.Context, mut c console.Console) ! {
	now := date.now(ctx)
	tasks := a.schedule.list(ctx, now)!
	locks := tasks.any(it.on_one_runner || it.without_overlapping)
	if locks && a.schedule_store_is('memory') {
		c.warn('Cache store `${first_of(a.app.config.cache.store, 'memory')}` keeps its locks in one process, so `without_overlapping` and `on_one_runner` can\'t see the other runs of the scheduler. Set `CACHE_STORE=database`, or call `use_cache` with a shared store.')
	}
	if c.flag_bool('json') {
		c.line(schedule_json(tasks, now)!)
		return
	}
	if tasks.len == 0 {
		c.info('No scheduled tasks found.')
		return
	}
	verbose := int(c.verbosity) >= int(console.Verbosity.verbose)
	repeats := tasks.any(it.repeat > 0)
	mut headers := ['Task']
	if verbose {
		headers << 'Command'
	}
	headers << 'Schedule'
	if repeats {
		headers << 'Repeat'
	}
	headers << 'Next run (UTC)'
	mut rows := [][]string{}
	for task in tasks {
		mut row := [if task.locked { task.name + ' [locked]' } else { task.name }]
		if verbose {
			row << task.command_line(os.file_name(os.executable()))
		}
		row << task.expression
		if repeats {
			row << if task.repeat == 0 { '' } else { log.duration_text(task.repeat) }
		}
		row << if task.has_next { task.next.format_ss() } else { 'No occurrence within four years' }
		rows << row
	}
	builtin_table(mut c, headers, rows)
}

// ScheduleRow is a task as schedule:list --json writes it, in the Go
// port's field order.
struct ScheduleRow {
	expression          string
	command             string
	description         ?string
	next_due_date       string
	next_due_date_human string
	timezone            string
	has_mutex           bool
	repeat_seconds      ?i64
	environments        []string
	on_one_server       bool
}

fn schedule_json(tasks []schedule.Listed, now time.Time) !string {
	mut rows := []ScheduleRow{}
	for task in tasks {
		if !task.has_next {
			return error('scheduled task `${task.name}` has no occurrence within four years')
		}
		rows << ScheduleRow{
			expression:          task.expression
			command:             task.command_line('app')
			description:         if task.named { ?string(task.name) } else { none }
			next_due_date:       task.next.format_ss() + ' +00:00'
			next_due_date_human: from_now(now, task.next)
			timezone:            'UTC'
			has_mutex:           task.locked
			repeat_seconds:      if task.repeat > 0 { ?i64(i64(task.repeat / time.second)) } else { none }
			environments:        task.environments
			on_one_server:       task.on_one_runner
		}
	}
	return jsontext.encode(rows)
}

// from_now is how far away next is, as Laravel's diffForHumans says it.
fn from_now(now time.Time, next time.Time) string {
	months := date.diff_in_months(now, next)
	seconds := i64((next - now) / time.second)
	for unit in [
		Unit{months / 12, 'year'},
		Unit{months, 'month'},
		Unit{seconds / (7 * 86400), 'week'},
		Unit{seconds / 86400, 'day'},
		Unit{seconds / 3600, 'hour'},
		Unit{seconds / 60, 'minute'},
		Unit{seconds, 'second'},
	] {
		if unit.count > 0 {
			return if unit.count == 1 {
				'1 ${unit.name} from now'
			} else {
				'${unit.count} ${unit.name}s from now'
			}
		}
	}
	return '0 seconds from now'
}

struct Unit {
	count i64
	name  string
}

fn (a &Application) interrupt_schedule(ctx context.Context, mut c console.Console) ! {
	if a.schedule_store_is('discard') {
		return error('cache store `${first_of(a.app.config.cache.store, 'discard')}` keeps nothing, so no scheduler would see this; set `CACHE_STORE` to a shared store, such as `database`, or call `use_cache` with one')
	}
	if a.schedule_store_is('memory') {
		c.warn('Cache store `${first_of(a.app.config.cache.store, 'memory')}` only reaches this process. Set `CACHE_STORE` to a shared store, such as `database`, or call `use_cache` with one.')
	}
	a.schedule.interrupt(ctx)!
	c.success('Interrupt signal sent.')
}

fn (a &Application) schedule_store_is(kind string) bool {
	store := a.schedule.cache().store()
	return match kind {
		'memory' { store is cache.MemoryStore }
		'discard' { store is cache.DiscardStore }
		else { false }
	}
}

fn first_of(values ...string) string {
	for v in values {
		if v != '' {
			return v
		}
	}
	return ''
}
