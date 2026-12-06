module processtest

import sync
import laravel.process

// Answer is a fake process's result or error: a Result, a sequence, timed
// out, failed to start, or an AnswerFunc.
pub interface Answer {
mut:
	answer(cmd &process.Command) !&process.Result
}

// Result is a scripted outcome. The zero value succeeds, with exit code 0
// and no output; another exit code fails.
pub struct Result {
pub:
	// output is what the process writes on standard output.
	output string
	// error_output is what it writes on standard error.
	error_output string
	// exit_code is its exit code.
	exit_code int
}

pub fn (mut r Result) answer(cmd &process.Command) !&process.Result {
	return &process.Result{
		command:      cmd.str()
		exit_code:    r.exit_code
		output:       r.output
		error_output: r.error_output
	}
}

// timed_out is an answer for a process that runs past its timeout after
// writing result's output: the run fails with a process.TimeoutError.
pub fn timed_out(result Result) Answer {
	return TimedOut{result}
}

struct TimedOut {
	result Result
}

fn (mut a TimedOut) answer(cmd &process.Command) !&process.Result {
	mut timeout, mut idle := cmd.timeout, false
	if timeout == 0 && cmd.idle_timeout > 0 {
		timeout, idle = cmd.idle_timeout, true
	}
	return process.TimeoutError{
		result:  &process.Result{
			command:      cmd.str()
			exit_code:    -1
			output:       a.result.output
			error_output: a.result.error_output
		}
		timeout: timeout
		idle:    idle
	}
}

// failed_to_start is an answer for a process that can't start, such as a
// missing program: the run fails with a process.StartError for cause.
pub fn failed_to_start(cause IError) Answer {
	return FailedToStart{cause}
}

struct FailedToStart {
	cause IError
}

fn (mut a FailedToStart) answer(cmd &process.Command) !&process.Result {
	return process.StartError{
		command: cmd.str()
		dir:     cmd.dir
		cause:   a.cause
	}
}

// AnswerFunc answers with what a function decides from the command:
//
//	processtest.AnswerFunc{fn (cmd &process.Command) processtest.Answer {
//		return processtest.Result{output: '${cmd.input.count('\n')}\n'}
//	}}
pub struct AnswerFunc {
pub:
	f fn (cmd &process.Command) Answer = unsafe { nil }
}

pub fn (mut a AnswerFunc) answer(cmd &process.Command) !&process.Result {
	mut answer := a.f(cmd)
	return answer.answer(cmd)
}

// Sequence answers matching processes with its answers in turn, then
// fails with process.NotFaked, unless when_empty gives one more.
@[heap]
pub struct Sequence {
mut:
	mu         &sync.Mutex = sync.new_mutex()
	answers    []Answer
	when_empty ?Answer
}

// sequence returns the answers in turn, such as timing out once and then
// succeeding:
//
//	processtest.sequence([processtest.timed_out(processtest.Result{}), processtest.Result{output: 'Synced\n'}])
pub fn sequence(answers []Answer) &Sequence {
	return &Sequence{
		answers: answers
	}
}

// when_empty answers with answer once the sequence has given all of its
// own, and returns it.
pub fn (mut s Sequence) when_empty(answer Answer) &Sequence {
	s.mu.lock()
	s.when_empty = answer
	s.mu.unlock()
	return s
}

pub fn (mut s Sequence) answer(cmd &process.Command) !&process.Result {
	s.mu.lock()
	mut next := ?Answer(none)
	if s.answers.len > 0 {
		next = s.answers[0]
		s.answers.delete(0)
	} else {
		next = s.when_empty
	}
	s.mu.unlock()
	mut answer := next or {
		return process.NotFaked{
			detail: 'the fake sequence for `${cmd.str()}` has no answers left: add more, or one for when_empty'
		}
	}
	return answer.answer(cmd)
}
