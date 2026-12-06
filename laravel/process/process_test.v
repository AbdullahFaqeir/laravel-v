module process

import context
import os
import strings
import time

// The Go port's process/process_test.go.

fn temp_runner() &Runner {
	dir := os.join_path(os.temp_dir(), 'process_${os.getpid()}_${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return new(base_path: dir)
}

fn test_run_passes_each_argument_as_written() {
	res := temp_runner().run(context.background(), 'printf', ['%s|', 'two words', "it's", '\$HOME'])!
	assert res.command == "printf '%s|' 'two words' 'it'\"'\"'s' '\$HOME'"
	assert res.output == "two words|it's|\$HOME|"
	assert res.exit_code == 0 && res.error_output == ''
}

fn test_a_failed_exit_is_a_result_unless_ensured() {
	script := "echo Importing...; echo 'No such file' >&2; exit 3"
	res := temp_runner().shell(context.background(), script)!
	assert res.exit_code == 3 && res.failed() && res.error_output == 'No such file\n'

	if _ := temp_runner().ensure_successful().shell(context.background(), script) {
		assert false, 'an ensured run of a failing script succeeded'
	} else {
		assert err is ExitError
		assert err.msg() == 'process: `${script}` failed with exit code 3\n\nOutput:\nImporting...\n\nError output:\nNo such file'
	}
}

fn test_errors_show_the_end_of_long_output() {
	r := &Result{
		command:   'bash import.sh'
		exit_code: 1
		output:    'é' + 'a'.repeat(1999)
	}
	r.ensure_successful() or {
		assert err.msg().ends_with('\n\nOutput:\n…' + 'a'.repeat(1999)), err.msg()
		return
	}
	assert false
}

fn test_a_missing_program_fails_to_start() {
	temp_runner().run(context.background(), 'laravel-no-such-program', ['--version']) or {
		assert err is StartError
		if err is StartError {
			assert err.command == 'laravel-no-such-program --version'
			assert err.cause is NotFoundError
		}
		temp_runner().run(context.background(), 'node report.js', []) or {
			assert err.msg().contains('pass each argument separately, as in run(ctx, "node", ["report.js"])'), err.msg()
			return
		}
		assert false
		return
	}
	assert false, 'a missing program started'
}

fn test_dir_is_relative_to_the_base_path() {
	base := os.real_path(os.join_path(os.temp_dir(), 'process_dir_${os.getpid()}'))
	os.mkdir_all(os.join_path(base, 'scripts'))!
	defer {
		os.rmdir_all(base) or {}
	}
	r := new(base_path: base)
	for d, want in {
		'':        base
		'scripts': os.join_path(base, 'scripts')
		'/':       '/'
	} {
		res := r.dir(d).run(context.background(), 'pwd', ['-P'])!
		assert res.output.trim_space() == want, 'dir(${d}) ran in ${res.output}'
	}
}

fn test_environment() {
	os.setenv('LARAVEL_INHERITED', 'inherited', true)
	os.setenv('LARAVEL_SECRET', 'secret', true)
	printenv := 'echo \${LARAVEL_INHERITED-unset} \${LARAVEL_SECRET-unset} \${IMPORT_PATH-unset}'

	base := temp_runner().env('IMPORT_PATH', 'storage/imports')
	assert base.unset_env('LARAVEL_SECRET').shell(context.background(), printenv)!.output == 'inherited unset storage/imports\n'
	assert base.shell(context.background(), printenv)!.output == 'inherited secret storage/imports\n', 'an option changed the runner it was called on'
	isolated := temp_runner().without_inheriting_env().env('NODE_ENV', 'production').run(context.background(),
		'/usr/bin/env', [])!
	assert isolated.output == 'NODE_ENV=production\n'
}

fn test_env_does_not_change_the_base_runners_unset_env() {
	os.setenv('LARAVEL_SECRET', 'secret', true)
	os.setenv('LARAVEL_OTHER', 'other', true)
	printenv := 'echo \${LARAVEL_SECRET-unset} \${LARAVEL_OTHER-unset}'
	base := temp_runner().unset_env('LARAVEL_SECRET').unset_env('LARAVEL_OTHER')
	derived := base.env('LARAVEL_SECRET', 'override')
	assert derived.shell(context.background(), printenv)!.output == 'override unset\n'
	assert base.shell(context.background(), printenv)!.output == 'unset unset\n'
}

fn test_input() {
	res := temp_runner().input('Taylor\nAbigail\n').run(context.background(), 'wc', ['-l'])!
	assert res.output.trim_space() == '2'
	without := temp_runner().timeout(5 * time.second).run(context.background(), 'cat', [])!
	assert without.output == ''
}

fn test_a_timeout_kills_the_process_and_what_it_started() {
	started := time.now()
	temp_runner().timeout(300 * time.millisecond).shell(context.background(), 'sleep 30 & echo $!; wait') or {
		assert err is TimeoutError
		if err is TimeoutError {
			assert !err.idle && err.timeout == 300 * time.millisecond && err.result.exit_code == -1
			assert_gone(err.result.output)
		}
		assert time.since(started) < 5 * time.second
		assert err.msg().contains('ran past its timeout of 300ms and was killed'), err.msg()
		return
	}
	assert false, 'the process outlived its timeout'
}

fn test_an_idle_timeout_resets_on_output() {
	res := temp_runner().timeout(0).idle_timeout(400 * time.millisecond).shell(context.background(),
		'for i in 1 2 3 4 5 6; do echo \$i; sleep 0.1; done')!
	assert res.output == '1\n2\n3\n4\n5\n6\n'

	temp_runner().timeout(0).idle_timeout(200 * time.millisecond).shell(context.background(), 'echo started; sleep 30') or {
		assert err is TimeoutError
		if err is TimeoutError {
			assert err.idle && err.result.output == 'started\n'
		}
		assert err.msg().contains('wrote no output for 200ms'), err.msg()
		return
	}
	assert false
}

fn test_the_end_of_the_context_kills_the_process() {
	mut background := context.background()
	mut ctx, cancel := context.with_timeout(mut background, 200 * time.millisecond)
	defer {
		cancel()
	}
	temp_runner().run(ctx, 'sleep', ['30']) or {
		assert err is EndedError, err.msg()
		assert err.msg().starts_with('process: `sleep 30` was stopped because its context ended: '), err.msg()
		temp_runner().run(ctx, 'true', []) or {
			assert err is EndedError, 'a process started after its context ended got ${err}'
			return
		}
		assert false
		return
	}
	assert false
}

fn test_a_run_doesnt_wait_for_programs_left_in_the_background() {
	started := time.now()
	res := temp_runner().shell(context.background(), 'sleep 3 & echo started')!
	assert res.output == 'started\n'
	assert time.since(started) < 2 * time.second, 'the run waited ${time.since(started)} for the background program'
}

struct Collect {
mut:
	text strings.Builder = strings.new_builder(64)
}

fn (mut c Collect) write(buf []u8) !int {
	c.text.write(buf)!
	return buf.len
}

fn test_writers_receive_output_as_its_written() {
	mut out := &Collect{}
	mut err_out := &Collect{}
	mut running := temp_runner().stdout(out).stderr(err_out).quietly().start_shell(context.background(),
		'echo building; echo warning >&2; sleep 0.3; echo built')!
	assert running.wait_until(context.background(), fn (chunk string) bool {
		return chunk.contains('warning')
	}), 'the warning never arrived'
	assert !running.is_done(), 'the warning arrived only once the process finished'
	res := running.wait()!
	assert out.text.after(0) == 'building\nbuilt\n'
	assert err_out.text.after(0) == 'warning\n'
	assert res.output == '' && res.error_output == ''
}

struct FailingWriter {}

fn (f FailingWriter) write(_ []u8) !int {
	return error('disk full')
}

fn test_a_failed_write_fails_the_run_once_the_process_finishes() {
	temp_runner().stdout(FailingWriter{}).shell(context.background(), 'echo a; touch finished') or {
		assert err.msg().contains("can't write the output of `echo a; touch finished`: disk full"), err.msg()
		return
	}
	assert false
}

fn test_wait_until_sees_output_from_the_start() {
	mut running := temp_runner().timeout(0).start_shell(context.background(), 'echo Listening on 13714; sleep 30')!
	defer {
		running.stop(0) or {}
	}
	time.sleep(200 * time.millisecond)
	assert running.wait_until(context.background(), fn (chunk string) bool {
		return chunk.contains('Listening')
	})

	mut exiting := temp_runner().start_shell(context.background(), 'echo Starting; exit 1')!
	assert !exiting.wait_until(context.background(), fn (chunk string) bool {
		return chunk.contains('Listening')
	})

	mut background := context.background()
	mut ctx, cancel := context.with_timeout(mut background, 100 * time.millisecond)
	defer {
		cancel()
	}
	assert !running.wait_until(ctx, fn (_ string) bool {
		return false
	})
}

fn test_stop_lets_a_process_clean_up() {
	mut running := temp_runner().timeout(0).start_shell(context.background(), "trap 'echo cleaned up; exit 0' TERM; echo ready; while true; do sleep 0.05; done")!
	running.wait_until(context.background(), fn (chunk string) bool {
		return chunk.contains('ready')
	})
	res := running.stop(5 * time.second)!
	assert res.exit_code == 0 && res.output == 'ready\ncleaned up\n', '${res}'
}

fn test_stop_kills_a_process_that_ignores_sigterm() {
	mut running := temp_runner().timeout(0).ensure_successful().start_shell(context.background(),
		"trap '' TERM; echo ready; sleep 30 & wait")!
	running.wait_until(context.background(), fn (chunk string) bool {
		return chunk.contains('ready')
	})
	started := time.now()
	res := running.stop(200 * time.millisecond)!
	assert res.exit_code == -1
	assert time.since(started) < 3 * time.second
	if _ := running.signal(.term) {
		assert false, 'a finished process took a signal'
	}
}

fn test_signal() {
	mut running := temp_runner().start_shell(context.background(), "trap 'echo reloaded; exit 0' USR2; echo ready; while true; do sleep 0.05; done")!
	running.wait_until(context.background(), fn (chunk string) bool {
		return chunk.contains('ready')
	})
	running.signal(.usr2)!
	res := running.wait()!
	assert res.output == 'ready\nreloaded\n' && running.pid() != 0, '${res}'
}

// assert_gone fails unless the process whose ID is in output has exited.
fn assert_gone(output string) {
	pid := output.trim_space().int()
	assert pid > 0, 'no process ID in ${output}'
	deadline := time.now().add(2 * time.second)
	for C.kill(pid, 0) == 0 && !zombie(pid) {
		assert time.now() < deadline, 'the program the process started, ${pid}, is still running'
		time.sleep(20 * time.millisecond)
	}
}

fn zombie(pid int) bool {
	stat := os.read_file('/proc/${pid}/stat') or { return false }
	return stat.all_after(') ').starts_with('Z')
}

// chunks gives both streams as they arrive, and a second loop picks up
// where an earlier one stopped.
fn test_chunks_yield_output_as_it_arrives() {
	mut running := temp_runner().start_shell(context.background(), 'echo first; sleep 0.2; echo second >&2; sleep 0.2; echo third')!
	mut got := []string{}
	first := running.next_chunk(context.background()) or { '' }
	got << first
	for {
		chunk := running.next_chunk(context.background()) or { break }
		got << chunk
	}
	assert got == ['first\n', 'second\n', 'third\n']
	res := running.wait()!
	assert res.output == 'first\nthird\n' && res.error_output == 'second\n'
}
