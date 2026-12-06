module schedule

import context
import laravel.cache
import laravel.event
import laravel.log
import laravel.queue
import laravel.unicode

// Schedule holds an application's scheduled tasks:
//
//	schedule: fn (mut s schedule.Schedule) {
//		s.command('emails:send').daily_at('13:00')
//		s.call('prune-sessions', prune).hourly()
//		schedule.job(mut s, PruneUploads{}).weekly()
//	}
@[heap]
pub struct Schedule {
mut:
	config Config
	tasks  []&Task
}

// Config is what a schedule runs its tasks with; the application fills it.
pub struct Config {
pub mut:
	cache       &cache.Cache = unsafe { nil }
	logger      &log.Logger  = unsafe { nil }
	// events receives TaskStarting, TaskFinished, TaskSkipped and
	// TaskFailed; without it, the dispatcher of the context's
	// application does, when there is one.
	events      &event.Dispatcher = unsafe { nil }
	environment string
	base_path   string
	// commands names the application's console commands.
	commands []string
	// run_command runs a console command of the application, and returns
	// its exit code and output.
	run_command fn (ctx context.Context, args []string) !CommandOutput = unsafe { nil }
	// output takes a task's output when it sends it to no file.
	output fn (text string) = unsafe { nil }
	// unit wraps each task's context, as a request's or a job's.
	unit fn (ctx context.Context) context.Context = unsafe { nil }
}

// CommandOutput is how a console command ended: its exit code and what it
// printed.
pub struct CommandOutput {
pub:
	code   int
	output string
}

// new makes an empty schedule.
pub fn new(config Config) &Schedule {
	mut c := config
	if isnil(c.logger) {
		c.logger = log.default_logger()
	}
	return &Schedule{
		config: c
	}
}

// cache returns the cache the schedule keeps its locks in.
pub fn (s &Schedule) cache() &cache.Cache {
	return s.config.cache
}

// use_cache sets the cache the schedule keeps its locks in.
pub fn (mut s Schedule) use_cache(c &cache.Cache) {
	s.config.cache = c
}

// call schedules a function, under a name.
pub fn (mut s Schedule) call(name string, run fn (ctx context.Context) !) &Task {
	mut task := new_task(.function, name)
	task.run = run
	task.named = true
	return s.add(task)
}

// command schedules one of the application's console commands, written as
// it is typed, with more arguments after it.
pub fn (mut s Schedule) command(line string, args ...string) &Task {
	trimmed := line.trim_space()
	mut task := new_task(.command, trimmed)
	mut words := []string{}
	if split_words := split(trimmed) {
		words = split_words.clone()
	} else {
		task.fail('the command line "${trimmed}" ${err.msg()}')
	}
	if task.invalid == '' {
		if words.len == 0 {
			task.fail('the command line is empty')
		} else {
			task.command = words[0]
			mut all := words[1..].clone()
			all << args
			task.args = all
		}
	}
	if args.len > 0 {
		task.name = (trimmed + ' ' + quoted(args).join(' ')).trim_space()
	}
	return s.add(task)
}

// exec schedules a program, with its arguments, run in the application's
// root.
pub fn (mut s Schedule) exec(program string, args ...string) &Task {
	mut words := [program]
	words << args
	mut task := new_task(.program, quoted(words).join(' '))
	task.command = program
	task.args = args
	return s.add(task)
}

// shell schedules a shell command, run with sh -c in the application's
// root.
pub fn (mut s Schedule) shell(script string) &Task {
	mut task := new_task(.shell, script)
	task.command = script
	return s.add(task)
}

// job schedules a queued job, dispatched to the application's queue each
// time it is due.
pub fn job[T](mut s Schedule, j T) &Task {
	mut task := new_task(.job, typeof[T]().name)
	task.dispatch = fn [j] [T](ctx context.Context, connection string, name string) ! {
		mut q := queue.from(ctx)
		if connection != '' {
			q = q.connection(connection)
		}
		if name != '' {
			q = q.on_queue(name)
		}
		q.dispatch[T](ctx, j)!
	}
	return s.add(task)
}

fn (mut s Schedule) add(task &Task) &Task {
	s.tasks << task
	return task
}

// check returns the problems of the tasks that can't run.
pub fn (s &Schedule) check() []string {
	mut problems := []string{}
	for task in s.tasks {
		if problem := task.check(s.config.commands) {
			problems << problem
		}
	}
	return problems
}

// tasks describes the scheduled tasks.
pub fn (s &Schedule) tasks() []TaskInfo {
	return s.tasks.map(it.info())
}

// split reads a command line into words, as a shell does: quotes, escapes,
// and a comment after #.
fn split(line string) ![]string {
	mut words := []string{}
	mut word := []rune{}
	mut in_word := false
	mut quote := rune(0)
	mut escaped := false
	for r in line.runes() {
		if escaped {
			word << r
			escaped = false
		} else if quote == `'` {
			if r == `'` {
				quote = 0
			} else {
				word << r
			}
		} else if quote == `"` {
			match r {
				`"` { quote = 0 }
				`\\` { escaped = true }
				else { word << r }
			}
		} else if r == `\\` {
			escaped = true
			in_word = true
		} else if r == `'` || r == `"` {
			quote = r
			in_word = true
		} else if r in [` `, `\t`, `\n`, `\r`, `\v`, `\f`] {
			if in_word {
				words << word.string()
				word = []rune{}
				in_word = false
			}
		} else if r == `#` && !in_word {
			return words
		} else {
			word << r
			in_word = true
		}
	}
	if quote != 0 || escaped {
		return error('has an unmatched quote or escape')
	}
	if in_word {
		words << word.string()
	}
	return words
}

// quoted quotes the arguments that a shell would read otherwise.
fn quoted(args []string) []string {
	return args.map(fn (arg string) string {
		if arg != '' && arg.runes().all(plain(it)) {
			return arg
		}
		return "'" + arg.replace("'", "'\\''") + "'"
	})
}

fn plain(r rune) bool {
	return unicode.is_letter(r) || unicode.is_digit(r) || r in '-_./:=,@%+'.runes()
}
