// Processes in an application, as the Go port's processtest tests check
// them: each application has its own fake, commands and tests reach the
// same one, patterns, sequences, answer functions, faked failures, output
// a line at a time, and failed assertions that list what ran.
module laraveltest

import context
import os
import strings
import time
import laravel
import laravel.config
import laravel.console
import laravel.process
import laravel.processtest
import laravel.routing
import laravel.web

// current shows the deployed commit.
fn current_deploy(mut r web.Request) web.Response {
	res := process.ensure_successful().run(r, 'git', ['log', '-1', '--format=%h %s']) or {
		return web.fail(err)
	}
	return web.text(res.output)
}

// PullCommand pulls the release with the application's runner.
struct PullCommand {}

fn (p PullCommand) name() string {
	return 'deploy:pull'
}

fn (p PullCommand) description() string {
	return 'Pull the release'
}

fn (p PullCommand) run(ctx context.Context, mut _ console.Console) ! {
	process.dir('releases').ensure_successful().run(ctx, 'git', ['pull'])!
}

fn deploy_app() &Client {
	return new(laravel.Options{
		root:     '/nonexistent-laravel-root'
		env:      {
			'APP_ENV': 'testing'
		}
		commands: [console.Command(PullCommand{})]
		routes:   laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/deploys/current', current_deploy)
			}
		}
	})
}

// deployer is an application at /srv/app, whose processes a test runs.
fn deployer() &Client {
	return new(laravel.Options{
		root: '/srv/app'
		env:  {
			'APP_ENV': 'testing'
		}
	})
}

fn test_each_application_has_its_own_fake() {
	for commit in ['a1b2c3 Fix the login redirect', 'd4e5f6 Add teams', '0a1b2c Bump Go'] {
		client := deploy_app()
		mut processes := processtest.new(client.context()).respond('git log *', processtest.Result{
			output: commit + '\n'
		})
		for _ in 0 .. 3 {
			client.get('/deploys/current').assert_ok().assert_see(commit)
		}
		processes.assert_ran_times("git log -1 '--format=%h %s'", 3)
	}
}

fn test_commands_and_tests_reach_the_same_fake() {
	client := deploy_app()
	mut processes := processtest.new(client.context()).respond('git pull', processtest.Result{
		error_output: 'fatal: not a git repository\n'
		exit_code:    128
	})
	process.ensure_successful().run(client.context(), 'git', ['pull']) or {
		assert err is process.ExitError
		assert err.msg() == 'process: `git pull` failed with exit code 128\n\nError output:\nfatal: not a git repository'
	}
	client.get('/deploys/current').assert_ok()
	client.command('deploy:pull').assert_failed()
	processes.assert_ran_in_order(['git pull', "git log -1 '--format=%h %s'", 'git pull'])
	processes.assert_ran_where(fn (cmd &process.Command) bool {
		return cmd.str() == 'git pull' && os.base(cmd.dir) == 'releases'
	})
}

fn test_the_first_matching_pattern_answers() {
	client := deployer()
	mut fake := processtest.new(client.context()).respond('git rev-parse *', processtest.Result{
		output: 'a1b2c3\n'
	}).respond('bash import.sh', processtest.Result{
		output:    'Importing...\n'
		exit_code: 1
	}).respond('convert * thumbnail.png', processtest.Result{
		output: 'converted\n'
	}).respond('*', processtest.Result{
		output: 'anything\n'
	})
	for args, want in {
		'git rev-parse HEAD':                 'a1b2c3\n|0'
		'bash import.sh':                     'Importing...\n|1'
		'bash import.sh --dry-run':           'anything\n|0'
		'convert my\tphoto.png thumbnail.png': 'converted\n|0'
		'git rev-parse':                      'anything\n|0'
	} {
		words := args.split(' ').map(it.replace('\t', ' '))
		res := process.run(client.context(), words[0], words[1..])!
		assert '${res.output}|${res.exit_code}' == want, '${words}: got ${res}'
	}
	fake.assert_ran("convert 'my photo.png' thumbnail.png")
	fake.assert_ran_where(fn (cmd &process.Command) bool {
		return cmd.program == 'convert' && cmd.args == ['my photo.png', 'thumbnail.png']
			&& cmd.dir == '/srv/app'
	})
}

fn test_unmatched_processes_succeed_unless_prevented() {
	client := deployer()
	processtest.new(client.context())
	res := process.shell(client.context(), 'rm -rf storage/cache')!
	assert res.successful() && res.output == ''

	other := deployer()
	mut prevented := processtest.new(other.context()).respond('git *', processtest.Result{}).prevent_stray_processes()
	process.run(other.context(), 'rm', ['-rf', 'storage']) or {
		assert err is process.NotFaked
		assert err.msg().contains('no fake matches `rm -rf storage`'), err.msg()
		prevented.assert_nothing_ran()
		return
	}
	assert false, 'a stray process ran'
}

fn test_sequences_answer_in_turn() {
	client := deployer()
	mut fake := processtest.new(client.context()).respond('rsync *', processtest.sequence([
		processtest.timed_out(processtest.Result{}),
		processtest.Result{
			output: 'synced\n'
		},
	])).respond('ls', processtest.sequence([processtest.Answer(processtest.Result{
		output: 'first\n'
	})]).when_empty(processtest.Result{
		output: 'empty\n'
	}))
	mut outputs := []string{}
	for _ in 0 .. 3 {
		res := process.run(client.context(), 'rsync', ['-a', 'storage/', 'backup:']) or {
			outputs << err.msg()
			continue
		}
		outputs << res.output
	}
	assert outputs == [
		'process: `rsync -a storage/ backup:` ran past its timeout of 1m0s and was killed',
		'synced\n',
		'process: no fake answers the process: the fake sequence for `rsync -a storage/ backup:` has no answers left: add more, or one for when_empty',
	]
	fake.assert_ran_times('rsync -a storage/ backup:', 2)
	for want in ['first\n', 'empty\n', 'empty\n'] {
		assert process.run(client.context(), 'ls', [])!.output == want
	}
}

fn test_answer_funcs_receive_the_command() {
	client := deployer()
	processtest.new(client.context()).respond('wc -l', processtest.AnswerFunc{fn (cmd &process.Command) processtest.Answer {
		return processtest.Result{
			output: '${cmd.input.count('\n')}\n'
		}
	}})
	res := process.input('Taylor\nAbigail\n').run(client.context(), 'wc', ['-l'])!
	assert res.output == '2\n'
}

fn test_faked_failures() {
	client := deployer()
	mut fake := processtest.new(client.context()).respond('ffmpeg *', processtest.timed_out(processtest.Result{
		output: 'frame=120\n'
	})).respond('convert *', processtest.failed_to_start(process.NotFoundError{
		program: 'convert'
	}))
	process.timeout(0).idle_timeout(30 * time.second).run(client.context(), 'ffmpeg', ['-i',
		'video.mp4', 'thumbnail.png']) or {
		assert err is process.TimeoutError
		if err is process.TimeoutError {
			assert err.idle && err.timeout == 30 * time.second && err.result.output == 'frame=120\n'
				&& err.result.exit_code == -1
		}
	}
	if _ := process.start(client.context(), 'convert', ['photo.png', 'thumbnail.png']) {
		assert false, 'a process that fails to start started'
	} else {
		assert err is process.StartError
		if err is process.StartError {
			assert err.dir == '/srv/app' && err.cause is process.NotFoundError
		}
	}
	fake.assert_ran('convert photo.png thumbnail.png')
}

fn test_a_canceled_context_does_not_start_a_faked_process() {
	client := deployer()
	mut fake := processtest.new(client.context())
	mut parent := client.context()
	mut ctx, cancel := context.with_cancel(mut parent)
	cancel()
	if _ := process.start(ctx, 'npm', ['run', 'build']) {
		assert false, 'a process started in an ended context'
	} else {
		assert err is process.EndedError, err.msg()
	}
	fake.assert_nothing_ran()
}

struct ProcessCollect {
mut:
	text strings.Builder = strings.new_builder(64)
}

fn (mut c ProcessCollect) write(buf []u8) !int {
	c.text.write(buf)!
	return buf.len
}

fn test_faked_output_arrives_a_line_at_a_time() {
	client := deployer()
	processtest.new(client.context()).respond('npm run build', processtest.Result{
		output:       'building\nbuilt\n'
		error_output: 'warning\n'
	})
	mut out := &ProcessCollect{}
	mut err_out := &ProcessCollect{}
	mut running := process.stdout(out).stderr(err_out).quietly().start(client.context(), 'npm',
		['run', 'build'])!
	mut parent := context.background()
	mut ctx, cancel := context.with_cancel(mut parent)
	cancel()
	if chunk := running.next_chunk(ctx) {
		assert false, 'an ended context read ${chunk}'
	}
	mut chunks := []string{}
	for {
		chunk := running.next_chunk(context.background()) or { break }
		chunks << chunk
	}
	assert chunks == ['building\n', 'built\n', 'warning\n']
	res := running.stop(time.second)!
	assert res.output == '' && out.text.after(0) == 'building\nbuilt\n' && err_out.text.after(0) == 'warning\n'
	assert running.pid() == 0
	running.signal(.term)!
}

fn test_failed_assertions_list_what_ran() {
	client := deployer()
	mut fake := processtest.new(client.context())
	mut failures := &[]string{}
	fake.report_to(fn [mut failures] (message string) {
		failures << message
	})
	process.run(client.context(), 'git', ['pull']) or {}
	process.shell(client.context(), 'bash import.sh | tee storage/logs/import.log') or {}

	fake.assert_ran('git push')
	fake.assert_ran_times('git pull', 2)
	fake.assert_not_ran('git pull')
	fake.assert_ran_in_order(['bash import.sh | tee storage/logs/import.log', 'git pull'])
	fake.assert_ran_where(fn (cmd &process.Command) bool {
		return cmd.program == 'npm'
	})
	fake.assert_nothing_ran()
	fake.assert_ran('git pull')

	ran := 'Ran:\n  git pull\n  bash import.sh | tee storage/logs/import.log'
	assert *failures == [
		"processtest: expected `git push` to run, but it didn't. " + ran,
		'processtest: expected `git pull` to run 2 times, but it ran 1. ' + ran,
		'processtest: expected `git pull` not to run, but it did. ' + ran,
		'processtest: expected exactly these processes to run, in order:\n  bash import.sh | tee storage/logs/import.log\n  git pull\n' +
			ran,
		'processtest: expected a matching process to run, but none did. ' + ran,
		'processtest: expected no processes to run, but 2 did. ' + ran,
	]
}

fn test_an_application_runs_real_processes_in_its_root() {
	root := os.join_path(os.temp_dir(), 'process_app_${os.getpid()}')
	os.mkdir_all(root)!
	defer {
		os.rmdir_all(root) or {}
	}
	client := new(laravel.Options{
		root: root
		env:  {
			'APP_ENV': 'testing'
		}
	})
	res := process.run(client.context(), 'pwd', ['-P'])!
	assert res.output.trim_space() == os.real_path(root)
}
