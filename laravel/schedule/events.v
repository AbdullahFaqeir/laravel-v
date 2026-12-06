module schedule

import time

pub enum Kind {
	function
	command
	program
	shell
	job
}

// TaskInfo describes a scheduled task, for listings and events.
pub struct TaskInfo {
pub:
	kind         Kind
	name         string
	command      string
	args         []string
	expression   string
	repeat       time.Duration
	environments []string
	on_one_runner bool
}

// command_line is the task as a shell would run it: a console command
// after program, a program or a shell command with its arguments quoted,
// or a function's or job's name.
pub fn (t TaskInfo) command_line(program string) string {
	mut command := ''
	match t.kind {
		.command {
			command = if program != '' { program + ' ' + t.command } else { t.command }
		}
		.program {
			command = t.command
		}
		.shell {
			return t.command
		}
		else {
			return t.name
		}
	}
	mut line := command
	for arg in t.args {
		line += " '" + arg.replace("'", "'\\''") + "'"
	}
	return line
}

// Result is how a run of a task ended.
pub struct Result {
pub:
	task      TaskInfo
	exit_code int
	err       ?IError
	duration  time.Duration
	// output is the file the task's output went to, if any.
	output string
}

pub fn (r Result) succeeded() bool {
	return r.err == none
}

// TaskStarting is dispatched before a task runs, TaskFinished after it
// ran, TaskSkipped when a check or a lock kept it from running, and
// TaskFailed when it failed.
pub struct TaskStarting {
pub:
	task TaskInfo
}

pub struct TaskFinished {
pub:
	result Result
}

pub struct TaskSkipped {
pub:
	task TaskInfo
}

pub struct TaskFailed {
pub:
	result Result
}
