module schedule

import context
import crypto.sha256
import encoding.binary
import time
import laravel.log

// Task is one scheduled task, which its methods configure:
//
//	s.command('emails:send').daily_at('13:00').without_overlapping()
@[heap]
pub struct Task {
mut:
	kind       Kind
	name       string
	named      bool
	command    string
	args       []string
	run        fn (ctx context.Context) !                                  = unsafe { nil }
	dispatch   fn (ctx context.Context, connection string, queue string) ! = unsafe { nil }
	queue      string
	connection string

	fields []string = ['*', '*', '*', '*', '*']
	repeat time.Duration

	blocking      bool
	on_one_runner bool
	overlap_for   time.Duration
	environments  []string
	windows       []Window
	whens         []fn (ctx context.Context) !bool
	skips         []fn (ctx context.Context) !bool

	befores []fn (ctx context.Context) !
	afters  []Hook

	output        string
	append_output bool

	invalid string
}

struct Hook {
	on  fn (succeeded bool) bool        = unsafe { nil }
	run fn (ctx context.Context, result Result) ! = unsafe { nil }
}

fn new_task(kind Kind, name string) &Task {
	return &Task{
		kind: kind
		name: name
	}
}

fn (mut t Task) fail(problem string) &Task {
	if t.invalid == '' {
		t.invalid = problem
	}
	return t
}

// name names the task, for listings, logs and its locks.
pub fn (mut t Task) name(name string) &Task {
	t.name = name
	t.named = true
	return t
}

// on_queue sends a scheduled job to a queue.
pub fn (mut t Task) on_queue(name string) &Task {
	t.queue = name
	return t
}

// on_connection sends a scheduled job to a queue connection.
pub fn (mut t Task) on_connection(name string) &Task {
	t.connection = name
	return t
}

// blocking runs the task before the tasks after it start, rather than
// alongside them.
pub fn (mut t Task) blocking() &Task {
	t.blocking = true
	return t
}

// on_one_runner runs the task on one server only, when several run the
// scheduler: the first to take the minute's lock in the cache runs it.
pub fn (mut t Task) on_one_runner() &Task {
	t.on_one_runner = true
	return t
}

// without_overlapping skips the task while its last run still runs, for
// up to a day.
pub fn (mut t Task) without_overlapping() &Task {
	return t.without_overlapping_for(24 * time.hour)
}

// without_overlapping_for is without_overlapping with a lock that expires
// after d, in case a run never releases it.
pub fn (mut t Task) without_overlapping_for(d time.Duration) &Task {
	if d <= 0 {
		return t.fail('the overlap lock needs a lifetime longer than zero, but it was given ${duration_text(d)}')
	}
	t.overlap_for = d
	return t
}

// environments runs the task only in these environments (APP_ENV).
pub fn (mut t Task) environments(environments ...string) &Task {
	t.environments = environments
	return t
}

// between runs the task only between two times of day, such as 08:00 and
// 17:00; a window past midnight wraps.
pub fn (mut t Task) between(start string, end string) &Task {
	return t.window(start, end, true)
}

// unless_between skips the task between two times of day.
pub fn (mut t Task) unless_between(start string, end string) &Task {
	return t.window(start, end, false)
}

fn (mut t Task) window(start string, end string, inside bool) &Task {
	from := parse_time(start) or { return t.fail(err.msg()) }
	to := parse_time(end) or { return t.fail(err.msg()) }
	t.windows << Window{from, to, inside}
	return t
}

// when runs the task only when check returns true.
pub fn (mut t Task) when(check fn (ctx context.Context) !bool) &Task {
	t.whens << check
	return t
}

// skip skips the task when check returns true.
pub fn (mut t Task) skip(check fn (ctx context.Context) !bool) &Task {
	t.skips << check
	return t
}

// before runs a function before the task; its error fails the task.
pub fn (mut t Task) before(run fn (ctx context.Context) !) &Task {
	t.befores << run
	return t
}

// after runs a function after the task.
pub fn (mut t Task) after(run fn (ctx context.Context, result Result) !) &Task {
	t.afters << Hook{fn (_ bool) bool {
		return true
	}, run}
	return t
}

// on_success runs a function after the task succeeds.
pub fn (mut t Task) on_success(run fn (ctx context.Context, result Result) !) &Task {
	t.afters << Hook{fn (succeeded bool) bool {
		return succeeded
	}, run}
	return t
}

// on_failure runs a function after the task fails.
pub fn (mut t Task) on_failure(run fn (ctx context.Context, result Result) !) &Task {
	t.afters << Hook{fn (succeeded bool) bool {
		return !succeeded
	}, run}
	return t
}

// send_output_to writes a command's, program's or shell command's output
// to a file, relative to the application's root, replacing it.
pub fn (mut t Task) send_output_to(path string) &Task {
	t.output = path
	t.append_output = false
	return t
}

// append_output_to appends the output to a file.
pub fn (mut t Task) append_output_to(path string) &Task {
	t.output = path
	t.append_output = true
	return t
}

// check reports a task that can't run.
fn (t &Task) check(commands []string) ?string {
	mut problem := t.invalid
	if problem != '' {
	} else if t.kind == .function && t.name == '' {
		problem = 'a function needs a name'
	} else if (t.kind == .function || t.kind == .job) && t.output != '' {
		problem = 'only commands, programs, and shell commands have output to send to a file: log from a function or job instead'
	} else if t.kind != .job && (t.queue != '' || t.connection != '') {
		problem = 'on_queue and on_connection only apply to jobs scheduled with schedule.job'
	} else if t.kind == .command && t.command.starts_with('schedule:') {
		problem = "the scheduler's commands can't be scheduled"
	} else if t.kind == .command && t.command !in commands {
		problem = 'the application has no command named ${t.command}'
	}
	if problem == '' {
		parse_expression(t.expression()) or { problem = err.msg() }
	}
	if problem != '' {
		return 'schedule: the task ${t.name}: ${problem}'
	}
	return none
}

fn (t &Task) expression() string {
	return t.fields.join(' ')
}

fn (t &Task) parsed() Expression {
	return parse_expression(t.expression()) or { Expression{} }
}

fn (t &Task) due(minute time.Time, environment string) bool {
	if t.environments.len > 0 && environment !in t.environments {
		return false
	}
	return t.parsed().matches(minute)
}

fn (t &Task) next(now time.Time) (time.Time, bool) {
	e := t.parsed()
	if t.repeat > 0 && e.matches(now) {
		step := i64(t.repeat / time.second)
		return time.unix(now.unix() - now.unix() % step + step), true
	}
	return e.next(now)
}

// lock_name names the task's locks after what it runs, as the Go port's
// lockName.
fn (t &Task) lock_name() string {
	mut digest := sha256.new()
	write := fn [mut digest] (value string) {
		mut size := []u8{len: 8}
		binary.big_endian_put_u64(mut size, u64(value.len))
		digest.write(size) or {}
		digest.write(value.bytes()) or {}
	}
	write(t.expression())
	write('')
	write(duration_text(t.repeat))
	write(t.name)
	write('${int(t.kind)}')
	write(t.command)
	for arg in t.args {
		write(arg)
	}
	return 'framework/schedule-' + digest.sum([]u8{}).hex()
}

fn (t &Task) overlap_key() string {
	return t.lock_name() + ':overlap'
}

fn (t &Task) info() TaskInfo {
	return TaskInfo{
		kind:          t.kind
		name:          t.name
		command:       t.command
		args:          t.args.clone()
		expression:    t.expression()
		repeat:        t.repeat
		environments:  t.environments.clone()
		on_one_runner: t.on_one_runner
	}
}

struct Window {
	start  int
	end    int
	inside bool
}

fn (w Window) admits(minute time.Time) bool {
	at := minute.hour * 60 + minute.minute
	mut within := w.start <= at && at <= w.end
	if w.start > w.end {
		within = at >= w.start || at <= w.end
	}
	return within == w.inside
}

// parse_time reads a time of day such as 13:00, in minutes.
fn parse_time(text string) !int {
	bad := error('the time "${text}" isn\'t a time of day such as 13:00')
	if text.len != 5 || text[2] != `:` {
		return bad
	}
	for i, c in text {
		if i != 2 && !c.is_digit() {
			return bad
		}
	}
	hour, minute := text[..2].int(), text[3..].int()
	if hour > 23 || minute > 59 {
		return bad
	}
	return hour * 60 + minute
}

fn duration_text(d time.Duration) string {
	return log.duration_text(d)
}
