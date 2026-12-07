// The Go port's console_test.go, output_test.go and markup_test.go.
module console

import context
import os
import time
import laravel.terminal

// TextReader is input someone typed, or piped.
struct TextReader {
mut:
	data []u8
}

fn (mut r TextReader) read(mut buf []u8) !int {
	if r.data.len == 0 {
		return io_eof()
	}
	n := copy(mut buf, r.data)
	r.data = r.data[n..].clone()
	return n
}

fn io_eof() IError {
	return IError(os.Eof{})
}

// BlockingReader is input that nobody ever types.
struct BlockingReader {}

fn (r BlockingReader) read(mut buf []u8) !int {
	for {
		time.sleep(time.hour)
	}
	return 0
}

// answering returns a console whose prompts read input, and its streams.
fn answering(input string) (&Console, &Buffer, &Buffer) {
	stdout, stderr := &Buffer{}, &Buffer{}
	c := new(&TextReader{
		data: input.bytes()
	}, stdout, stderr)
	return c, stdout, stderr
}

fn quiet_console() (&Console, &Buffer, &Buffer) {
	stdout, stderr := &Buffer{}, &Buffer{}
	return new(none, stdout, stderr), stdout, stderr
}

fn test_ask_asks_again_until_the_answer_is_accepted() {
	mut c, _, stderr := answering('\nnot-an-email\n  taylor@laravel.com  \n')
	email := c.ask(context.background(), 'Email?', required(), validate[string](fn (answer string) ! {
		if !answer.contains('@') {
			return error('Enter an email address.')
		}
	}))!
	assert email == 'taylor@laravel.com'
	// Piped input isn't echoed, so the warning follows the question.
	assert stderr.str().starts_with('Email?   An answer is required.\nEmail?   Enter an email address.\nEmail? \n'), stderr.str()
}

fn test_prompts_take_their_default() {
	mut c, _, _ := answering('\n\n\n')
	ctx := context.background()
	assert c.ask(ctx, 'Which queue?', default('high'))! == 'high'
	assert c.confirm(ctx, 'Continue?', true)!
	assert c.choice(ctx, 'Which environment?', ['production', 'staging'], default('staging'))! == 'staging'
}

fn test_choice_takes_a_name_or_a_number() {
	mut c, _, stderr := answering('3\n2\nstaging\n')
	choices := ['production', 'staging']
	ctx := context.background()
	assert c.choice(ctx, 'Which environment?', choices)! == 'staging'
	assert c.choice(ctx, 'Which environment?', choices)! == 'staging'
	assert stderr.str().starts_with('  1) production\n  2) staging\nWhich environment?   Choose one'), stderr.str()
}

enum Environment {
	production = 1
	staging
}

const environments = [
	Item[Environment]{
		value: .production
		label: 'Production'
		hint:  'Live customer traffic'
	},
	Item[Environment]{
		value: .staging
		label: 'Staging'
		hint:  'Testing environment'
	},
]

fn test_select_returns_the_value_of_the_item_picked() {
	mut c, _, stderr := answering('staging\n1\nStaging\n\n')
	ctx := context.background()
	no_production := validate[Environment](fn (env Environment) ! {
		if env == .production {
			return error('Use staging for this.')
		}
	})
	assert c.select_one[Environment](ctx, 'Which environment?', environments, no_production)! == .staging
	assert c.select_one[Environment](ctx, 'Which environment?', environments, default(Environment.production))! == .production
	want := '  1) Production  Live customer traffic\n  2) Staging  Testing environment\n' +
		'Which environment?   Choose one of the options, by its name or its number.\n' +
		'Which environment?   Use staging for this.\n'
	assert stderr.str().starts_with(want), stderr.str()
	assert stderr.str().contains('Which environment? [Production]'), stderr.str()
}

fn test_multi_select_returns_the_values_picked_in_the_items_order() {
	mut c, _, _ := answering('Staging, 1\n\n')
	ctx := context.background()
	assert c.multi_select[Environment](ctx, 'Where?', environments)! == [Environment.production, .staging]
	assert c.multi_select[Environment](ctx, 'Where?', environments, defaults(Environment.staging))! == [
		Environment.staging,
	]
}

fn test_an_option_of_the_wrong_type_is_an_error() {
	mut c, _, _ := quiet_console()
	ctx := context.background()
	if _ := c.choice(ctx, 'Which environment?', ['production', 'staging'], default(Environment.staging)) {
		assert false, 'a default of the wrong type was taken'
	} else {
		assert err.msg().contains('is a console.Environment, but its answers are string'), err.msg()
	}
	if _ := c.ask(ctx, 'How many?', default('3'), validate[int](fn (n int) ! {})) {
		assert false, 'a check of the wrong type was taken'
	} else {
		assert err.msg().contains("validates its answers as int, but they're string"), err.msg()
	}
}

fn test_prompts_without_anyone_to_answer() {
	mut c, _, _ := quiet_console()
	ctx := context.background()
	assert !c.confirm(ctx, 'Delete everything?', false)!
	if _ := c.ask(ctx, "What is the user's name?") {
		assert false
	} else {
		assert err.msg().contains('nobody can give one'), err.msg()
	}
}

fn test_a_prompt_stops_when_its_context_ends() {
	mut background := context.background()
	ctx, cancel := context.with_cancel(mut background)
	cancel()
	mut c := new(BlockingReader{}, &Buffer{}, &Buffer{})
	if _ := c.ask(ctx, 'Name?') {
		assert false
	} else {
		assert err.msg() == 'context canceled'
	}
}

fn test_quiet_shows_only_errors() {
	mut c, stdout, stderr := quiet_console()
	c.verbosity = .quiet
	c.line('result')
	c.table(['Name'], [['Taylor']])
	c.info('info')
	c.verbose('detail')
	c.error('failed')
	assert stdout.str() == ''
	assert stderr.str() == 'failed\n'
}

fn test_verbose_shows_detail() {
	mut c, stdout, stderr := quiet_console()
	c.verbose('hidden')
	c.verbosity = .verbose
	c.verbose('shown')
	c.table(['Name', 'Email'], [['Taylor', 'taylor@laravel.com']])
	table := '┌────────┬────────────────────┐\n' + '│ Name   ┆ Email              │\n' +
		'╞════════╪════════════════════╡\n' + '│ Taylor ┆ taylor@laravel.com │\n' +
		'└────────┴────────────────────┘\n'
	assert stdout.str() == table
	assert stderr.str() == 'shown\n'
}

fn test_formatted_messages() {
	mut c, stdout, stderr := quiet_console()
	c.verbosity = .verbose
	c.line('${3} users')
	c.info('Importing ${'users.csv'}.')
	c.success('Imported ${3} users.')
	c.step('Step ${2}')
	c.warn('Skipped "bad row".')
	c.error('row ${7} failed')
	c.verbose('read ${120} bytes')
	assert stdout.str() == '3 users\n'
	assert stderr.str() == 'Importing users.csv.\nImported 3 users.\nStep 2\nSkipped "bad row".\nrow 7 failed\nread 120 bytes\n'
}

fn test_a_multiline_answer_from_a_pipe_ends_at_an_empty_line() {
	mut c, _, _ := answering('A blog\nfor cats\n\nnext answer\n')
	ctx := context.background()
	assert c.ask(ctx, 'Describe your project', multiline())! == 'A blog\nfor cats'
	assert c.ask(ctx, 'Next?')! == 'next answer'
}

fn test_progress_off_a_terminal_shows_only_its_last_message() {
	mut c, stdout, stderr := answering('')
	mut bar := c.progress(3, 'Deleting drafts...')
	bar.advance(3)
	bar.finish('Drafts deleted.')
	bar.fail('Ended twice.')
	users := c.spin[[]string]('Loading users...', fn () ![]string {
		return ['Taylor']
	})!
	assert users.len == 1
	assert stderr.str() == 'Drafts deleted.\nLoading users...\n'
	assert stdout.len() == 0
}

fn test_quiet_progress_shows_only_a_failure() {
	mut c, _, stderr := answering('')
	c.verbosity = .quiet
	mut bar := c.progress(1, 'Importing...')
	bar.finish('Imported.')
	mut spinner := c.spinner('Syncing...')
	spinner.fail("Couldn't sync.")
	assert stderr.str() == "Couldn't sync.\n"
}

fn test_ctrl_c_stops_a_prompt_of_a_command_that_traps_it() {
	mut c := new(BlockingReader{}, &Buffer{}, &Buffer{})
	signals := chan os.Signal{cap: 2}
	c.signals = signals
	signals <- .hup
	signals <- .int
	if _ := c.ask(context.background(), 'Name?') {
		assert false
	} else {
		assert err is ExitError
		if err is ExitError {
			assert err.code == 130
		}
	}
}

fn test_shutdown_signals() {
	assert os.Signal.int in shutdown_signals()
}

fn test_markup_without_colors_shows_the_text() {
	mut c, stdout, _ := quiet_console()
	c.markup('<fg=black;bg=cyan> Notice </> <fg=emerald-400;options=bold>Ready</>')
	c.markup('<fg=nope>kept</> <fg=red;fg=blue>twice</> </> \\<b> a\\\\b <unclosed')
	c.markup('<fg=sky-400>Hello, ' + escape('<fg=red>Taylor</>\x1b[31m\a') + '.</>')
	want := ' Notice  Ready\n' + '<fg=nope>kept</> <fg=red;fg=blue>twice</> </> <b> a\\b <unclosed\n' +
		'Hello, <fg=red>Taylor</>.\n'
	assert stdout.str() == want
}

fn test_verbosity_levels_show_their_detail() {
	for level, want in {
		Verbosity.normal: ''
		.verbose:         'v\n'
		.very_verbose:    'v\nvv 2\n'
		.debug:           'v\nvv 2\ndebug 3\n'
	} {
		mut c, _, stderr := quiet_console()
		c.verbosity = level
		c.verbose('v')
		c.very_verbose('vv ${2}')
		c.debug('debug ${3}')
		assert stderr.str() == want, '${level}'
	}
}

fn test_note_and_new_line() {
	mut c, stdout, stderr := quiet_console()
	c.line('Import complete.')
	c.new_line()
	c.line('Next steps...')
	c.note('Next steps', 'Review your configuration.')
	assert stdout.str() == 'Import complete.\n\nNext steps...\n'
	assert stderr.str() == 'Next steps\nReview your configuration.\n'
}

fn test_multi_choice_takes_names_or_numbers() {
	mut c, _, stderr := answering('admin, 9\n3, admin\n\n')
	roles := ['admin', 'editor', 'viewer']
	ctx := context.background()
	assert c.multi_choice(ctx, 'Which roles?', roles)! == ['admin', 'viewer']
	assert c.multi_choice(ctx, 'Which roles?', roles, defaults('viewer', 'editor'))! == [
		'editor',
		'viewer',
	]
	assert stderr.str().contains('Which roles?   Choose from the options'), stderr.str()
	assert stderr.str().contains('Which roles? [editor, viewer]'), stderr.str()
}

fn test_multi_choice_checks_whats_picked() {
	mut c, _, _ := answering('\neditor\n')
	ctx := context.background()
	assert c.multi_choice(ctx, 'Which roles?', ['admin', 'editor'], required(), validate[string](fn (role string) ! {
		if role == 'admin' {
			return error('Only the owner may grant admin.')
		}
	}))! == ['editor']
	mut nobody, _, _ := quiet_console()
	assert nobody.multi_choice(ctx, 'Which roles?', ['admin'], defaults[string]())!.len == 0
	if _ := nobody.multi_choice(ctx, 'Which roles?', ['admin']) {
		assert false, 'multi_choice without defaults and no one to answer succeeded'
	}
	if _ := nobody.multi_choice(ctx, 'Which roles?', ['admin'], defaults('owner')) {
		assert false, "multi_choice took a default that isn't a choice"
	}
}

fn test_a_hint_shows_with_the_question() {
	mut c, _, stderr := answering('taylor\n')
	c.ask(context.background(), 'Username?', hint('Letters only.'), placeholder('taylor'))!
	assert stderr.str() == '  Letters only.\nUsername? \n'
}

fn test_progress_each_runs_each_item_and_stops_at_an_error() {
	mut c, stdout, stderr := answering('')
	mut seen := &[]string{}
	c.progress_each[string]('Importing users...', ['Taylor', 'Abigail'], fn [mut seen] (name string, mut bar Progress) ! {
		bar.message('Importing ${name}...')
		seen << name
	})!
	assert *seen == ['Taylor', 'Abigail']
	if _ := c.progress_each[int]('Importing users...', [1, 2, 3], fn (n int, mut bar Progress) ! {
		bar.message('Importing row ${n}...')
		if n == 2 {
			return error('the row is broken')
		}
	})
	{
		assert false
	} else {
		assert err.msg() == 'the row is broken'
	}
	if _ := c.progress_each[int]('Waiting...', [1], fn (_ int, mut _ Progress) ! {
		return error('context canceled')
	})
	{
		assert false
	}
	assert stdout.len() == 0
	assert stderr.str() == 'Importing users...\nImporting row 2...\nWaiting...\n'
}

fn test_a_progress_group_off_a_terminal_shows_each_end() {
	mut c, stdout, stderr := answering('')
	mut group := c.progress_group('Preparing...')
	mut assets := group.spinner('Building assets...')
	mut records := group.progress(2, 'Importing records...')
	records.advance(2)
	records.finish('Records imported.')
	assets.cancel('Assets skipped.')
	group.finish('Ready.')
	mut late := group.spinner('Too late.')
	late.finish('Not shown.')
	assert stdout.len() == 0
	assert stderr.str() == 'Records imported.\nAssets skipped.\nReady.\n'
}

// TestMarkupStylesForEachTerminal.
fn test_markup_styles_for_each_terminal() {
	for markup, want in {
		'<fg=emerald-400>Ready</>':                     ['rgb', '\x1b[38;2;0;212;146mReady\x1b[0m']
		'<fg=emerald-400>Ready</> ':                    ['indexed', '\x1b[38;5;42mReady\x1b[0m ']
		'<bg=#f00>!</>':                                ['ansi', '\x1b[101m!\x1b[0m']
		'<fg=bright-blue;options=bold,underscore>x</>': ['rgb', '\x1b[94m\x1b[1m\x1b[4mx\x1b[0m']
		'<fg=red>a<options=bold>b</>c</>d':             ['ansi', '\x1b[31ma\x1b[0m\x1b[31m\x1b[1mb\x1b[0m\x1b[31mc\x1b[0md']
		'<fg=red><x>y</></>':                           ['ansi', '\x1b[31m<x>y\x1b[0m\x1b[31m</>\x1b[0m']
	} {
		colors := match want[0] {
			'rgb' { terminal.Colors.rgb }
			'indexed' { terminal.Colors.indexed }
			else { terminal.Colors.ansi }
		}
		assert render(markup, colors) == want[1], markup
	}
}
