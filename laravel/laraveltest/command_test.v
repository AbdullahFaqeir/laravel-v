// The Go port's laraveltest/command_test.go: running a command with
// scripted answers and signals, and the assertions on what it printed.
module laraveltest

import context
import os
import laravel
import laravel.config
import laravel.console

// CreateUser asks for a user's details, as a command that creates one
// would.
struct CreateUser {}

fn (u CreateUser) name() string {
	return 'user:create'
}

fn (u CreateUser) description() string {
	return 'Create a user'
}

fn (u CreateUser) flags(mut f console.Flags) {
	f.bool_var('admin', false, 'Make the user an administrator')
}

fn (u CreateUser) run(ctx context.Context, mut c console.Console) ! {
	name := c.ask(ctx, "What is the user's name?", console.required())!
	confirmed := c.confirm(ctx, 'Create the user?', true)!
	if !confirmed {
		c.warn('Cancelled.')
		return console.exit(3)
	}
	c.line('${name} (admin: ${c.flag_bool('admin')}) in ${config.from(ctx).app.env}')
	c.success('User created.')
}

fn command_client(commands ...console.Command) &Client {
	mut list := []console.Command{}
	list << commands
	if list.len == 0 {
		list << CreateUser{}
	}
	return new(laravel.Options{
		root:     '/nonexistent-laravel-root'
		commands: list
	}, Setup{})
}

fn test_a_command_runs_with_scripted_answers() {
	client := command_client()
	client.command('user:create --admin', answer("What is the user's name?", 'Taylor'),
		answer('Create the user?', 'yes')).assert_successful().assert_output_contains('Taylor (admin: true) in testing').assert_error_output_contains('User created.')
	client.command('user:create', answer("What is the user's name?", 'Taylor'), answer('Create the user?',
		'n')).assert_exit_code(3).assert_error_output_contains('Cancelled.')
}

// PickRoles asks which roles to grant, from a menu.
struct PickRoles {}

fn (p PickRoles) name() string {
	return 'roles:pick'
}

fn (p PickRoles) description() string {
	return 'Pick roles'
}

fn (p PickRoles) run(ctx context.Context, mut c console.Console) ! {
	roles := c.multi_choice(ctx, 'Which roles?', ['admin', 'editor', 'viewer'])!
	c.line(roles.join('+'))
}

fn test_answering_a_menu_shows_only_what_the_command_prints() {
	command_client(PickRoles{}).command('roles:pick', answer('Which roles?', 'viewer, admin')).assert_successful().assert_output_contains('admin+viewer').assert_error_output_missing('editor')
}

fn test_a_command_without_answers_takes_the_prompts_defaults() {
	result := command_client().command('user:create')
	result.assert_failed().assert_exit_code(1)
	err := result.err or { panic('user:create succeeded') }
	assert err.msg().contains("What is the user's name?"), err.msg()
}

fn test_a_mistake_on_the_command_line_exits_with_status_2() {
	command_client().command('user:create --admn').assert_exit_code(2)
	command_client().command_args(['user:create', '--admin=maybe']).assert_exit_code(2)
}

// SendDigest fails with an error, as a command whose mail server refuses
// the digest would.
struct SendDigest {}

fn (s SendDigest) name() string {
	return 'digest:send'
}

fn (s SendDigest) description() string {
	return 'Send the weekly digest'
}

fn (s SendDigest) run(_ context.Context, mut c console.Console) ! {
	c.info('Sending the digest...')
	return error('the mail server refused the digest')
}

fn test_a_commands_error_is_printed_on_standard_error_as_it_is_when_it_runs() {
	client := command_client(SendDigest{}, CreateUser{})
	client.command('digest:send').assert_exit_code(1).assert_error_output_contains('Sending the digest...').assert_output_missing('the mail server refused the digest').assert_error_output_contains('the mail server refused the digest')
	cancelled := client.command('user:create', answer("What is the user's name?", 'Taylor'),
		answer('Create the user?', 'no')).assert_exit_code(3)
	assert cancelled.stderr.trim_space().ends_with('Cancelled.'), cancelled.stderr
}

// recorded runs a command through a recording client and returns the
// failures its run and the assertions in check recorded.
fn recorded(line string, check fn (r CommandResult), options ...CommandOption) []string {
	client, failures := command_client().recording()
	check(client.command(line, ...options))
	mut f := unsafe { failures }
	return f.all()
}

fn test_answers_that_dont_match_the_questions_fail_the_test() {
	for options, want in {
		'another question':     ['Create the user?|yes']
		'an answer left over':  ["What is the user's name?|Taylor", 'Create the user?|yes',
			'Send a welcome email?|yes']
		'too few answers':      ["What is the user's name?|Taylor"]
	} {
		mut answers := []CommandOption{}
		for line in want {
			answers << answer(line.all_before('|'), line.all_after('|'))
		}
		failure := match options {
			'another question' { 'the command asked "What is the user\'s name?", but the test\'s next answer is to "Create the user?"' }
			'an answer left over' { 'the command didn\'t ask "Send a welcome email?"' }
			else { 'the command asked "Create the user?", which the test doesn\'t answer' }
		}
		failures := recorded('user:create', fn (_ CommandResult) {}, ...answers)
		assert failures.join('\n').contains(failure), '${options}: ${failures}'
	}
}

fn test_command_splits_the_line_as_a_shell_would() {
	command_client().command('user:create --admin', answer("What is the user's name?",
		'Taylor Otwell'), answer('Create the user?', 'y')).assert_output_contains('Taylor Otwell (admin: true)')
	command_client().command('help "user:create"').assert_successful().assert_output_contains('Make the user an administrator')
}

// WatchFeeds refreshes feeds until a signal it traps stops it.
struct WatchFeeds {}

fn (w WatchFeeds) name() string {
	return 'feeds:watch'
}

fn (w WatchFeeds) description() string {
	return 'Refresh feeds until stopped'
}

fn (w WatchFeeds) signals() []os.Signal {
	return [os.Signal.int]
}

fn (w WatchFeeds) run(ctx context.Context, mut c console.Console) ! {
	signals := c.signals or { return error('no signals') }
	mut cx := ctx
	done := cx.done()
	select {
		sig := <-signals {
			c.info('Stopped on ${console.signal_name(sig)}.')
			return
		}
		_ := <-done {
			return cx.err()
		}
	}
}

fn test_a_signal_reaches_a_command_that_traps_it() {
	command_client(WatchFeeds{}, CreateUser{}).command('feeds:watch', signal(.int)).assert_successful().assert_error_output_contains('Stopped on interrupt.').assert_output_missing('Stopped')
	failures := recorded('user:create --admin', fn (_ CommandResult) {}, signal(.hup),
		answer("What is the user's name?", 'Taylor'), answer('Create the user?', 'yes'))
	assert failures.join('\n').contains("the command didn't receive the signal hangup"), '${failures}'
}

fn test_output_missing_assertions() {
	command_client().command('user:create -q', answer("What is the user's name?", 'Taylor'),
		answer('Create the user?', 'yes')).assert_no_output().assert_output_missing('Taylor').assert_output_missing('User created.')
	checks := {
		'output':   fn (r CommandResult) {
			r.assert_output_missing('Taylor')
		}
		'warnings': fn (r CommandResult) {
			r.assert_error_output_missing('Cancelled')
		}
		'anything': fn (r CommandResult) {
			r.assert_no_output()
		}
	}
	for name, confirm_ in {
		'output':   'yes'
		'warnings': 'no'
		'anything': 'yes'
	} {
		want := match name {
			'output' { 'the command\'s output contains "Taylor"' }
			'warnings' { 'the command\'s messages contain "Cancelled"' }
			else { 'the command printed output, want none' }
		}
		failures := recorded('user:create', checks[name] or { panic(name) }, answer("What is the user's name?",
			'Taylor'), answer('Create the user?', confirm_))
		assert failures.join('\n').contains(want), '${name}: ${failures}'
	}
}

fn test_an_output_assertion_names_the_stream_that_has_the_text() {
	// "User created." is a message, on standard error, and the user's line
	// is a result, on standard output. Each is asserted on the wrong stream.
	failures := recorded('user:create', fn (r CommandResult) {
		r.assert_output_contains('User created.').assert_error_output_contains('Taylor (admin: false)').assert_output_contains('Not printed')
	}, answer("What is the user's name?", 'Taylor'), answer('Create the user?', 'yes'))
	want := ['check them with assert_error_output_contains', 'check it with assert_output_contains',
		'']
	assert failures.len == want.len, '${failures}'
	for i, hint in want {
		assert !(hint == '' && failures[i].contains('check')) && failures[i].contains(hint), 'failure ${i} is ${failures[i]}'
	}
}
