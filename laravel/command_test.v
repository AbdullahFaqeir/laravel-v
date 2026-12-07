// The Go port's command_test.go: the command line, usage errors, help,
// global options, exit statuses, signals and aliases.
module laravel

import context
import os
import time
import laravel.config
import laravel.console
import laravel.routing
import laravel.web

#include <signal.h>

fn C.kill(pid int, sig int) int

fn show_text(mut r web.Request) web.Response {
	return web.text('shown')
}

// command_app returns an application with two routes, as the Go port's
// tests' application.
fn command_app(commands []console.Command) &Application {
	return new(Options{
		root:     '/nonexistent-laravel-root'
		env:      {
			'APP_ENV': 'testing'
			'APP_KEY': 'base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
		}
		commands: commands
		routes:   Routes{
			web:    fn (mut route routing.Router, _ &config.Config) {
				route.get('/users/{user}', show_text).name('users.show')
			}
			api:    fn (mut route routing.Router, _ &config.Config) {
				route.post('/orders', show_text)
			}
			health: '/up'
		}
	}) or { panic(err) }
}

struct Ran {
	stdout string
	stderr string
	err    ?IError
}

// run_line runs a command line as `app` with captured streams.
fn run_line(mut a Application, args ...string) Ran {
	mut c := console.parse([])
	c.capture()
	return run_with(mut a, mut c, args)
}

fn run_with(mut a Application, mut c console.Console, args []string) Ran {
	a.call_line('app', args, mut c, false, map[string]string{}) or {
		return Ran{
			stdout: c.output()
			stderr: c.error_output()
			err:    err
		}
	}
	return Ran{
		stdout: c.output()
		stderr: c.error_output()
	}
}

fn error_text(r Ran) string {
	err := r.err or { return '' }
	return err.msg()
}

// TestCommandLineMistakesAreUsageErrors.
fn test_command_line_mistakes_are_usage_errors() {
	mut a := command_app([])
	for args, want in {
		'rouet:list':                                                     "unknown command `rouet:list`\n\nUsage: app [OPTIONS] <COMMAND>\n\nFor more information, try `--help`."
		'route:list|users':                                               'unexpected argument `users`\n\nUsage: app route:list [OPTIONS]\n\nFor more information, try `--help`.'
		'route:list|-bogus=users':                                        'unexpected argument `-bogus`\n\nUsage: app route:list [OPTIONS]\n\nFor more information, try `--help`.'
		'serve|-port|web':                                                'invalid value `web` for `--port`\nexpected a whole number\n\nFor more information, try `--help`.'
		'route:list|--json=yes':                                          'invalid value `yes` for `--json`\nexpected true or false\n\nFor more information, try `--help`.'
		'make:migration':                                                 'missing required argument `<NAME>`\n\nUsage: app make:migration [OPTIONS] <NAME>\n\nFor more information, try `--help`.'
		'serve|--port=web':                                               'invalid value `web` for `--port`\nexpected a whole number\n\nFor more information, try `--help`.'
		'serve|--port|99999':                                             'invalid value `99999` for `--port`\nexpected a number from 0 to 65535\n\nFor more information, try `--help`.'
		'serve|--port':                                                   'argument `--port` requires a value\n\nFor more information, try `--help`.'
		'help|rouet:list':                                                'unknown command `rouet:list`\n\nUsage: app [OPTIONS] <COMMAND>\n\nFor more information, try `--help`.'
		'list|-q|-v':                                                     "argument `--quiet` can't be used with `--verbose`\n\nUsage: app list [OPTIONS]\n\nFor more information, try `--help`."
		'make:migration|create_posts_table|--create|posts|--table|posts': "argument `--create` can't be used with `--table`\n\nUsage: app make:migration [OPTIONS] <NAME>\n\nFor more information, try `--help`."
	} {
		r := run_line(mut a, ...args.split('|'))
		if args.starts_with('help|') {
			// help prints the mistake itself, as a built-in command does.
			assert r.stderr == want + '\n', args
			continue
		}
		err := r.err or { panic('${args} succeeded') }
		assert err is console.ExitError, args
		if err is console.ExitError {
			assert err.code == 2, args
		}
		assert (printed_error(err) or { error('') }).msg() == want, args
	}
}

const routes_help = 'List registered routes\n\n' + 'Usage: app route:list [OPTIONS]\n\n' + 'Options:\n' +
	'      --handler <TEXT>\n          Only include handlers containing this text\n\n' +
	'      --json\n          Print the routes as JSON\n\n' +
	'      --method <METHOD>\n          Only include routes that answer this method\n\n' +
	"      --middleware\n          Show each route's middleware under its handler, as -v does\n\n" +
	'      --name <TEXT>\n          Only include names containing this text\n\n' +
	'      --path <TEXT>\n          Only include URIs containing this text\n\n' +
	'  -q, --quiet\n          Show errors only\n\n' +
	'  -v, --verbose\n          Increase output detail (-v, -vv, -vvv)\n\n' +
	'  -n, --no-interaction\n          Use prompt defaults without asking questions\n\n' +
	'  -h, --help\n          Print help\n'

// TestHelpDescribesTheCommands.
fn test_help_describes_the_commands() {
	mut a := command_app([])
	for args in [['help'], ['--help'], ['-help'], ['-h'], ['list']] {
		r := run_line(mut a, ...args)
		assert r.err == none, '${args}'
		assert r.stdout.starts_with('Laravel for V\n\nUsage: app [OPTIONS] <COMMAND>\n'), r.stdout
		assert r.stdout.contains('\nOptions:\n  -q, --quiet           Show errors only\n  -v, --verbose         Increase output detail (-v, -vv, -vvv)\n  -n, --no-interaction  Use prompt defaults without asking questions\n  -h, --help            Print help\n'), r.stdout
		assert r.stdout.contains('\n cache\n  cache:clear           Clear the application cache\n  cache:prune           Prune expired cache entries\n'), r.stdout
		assert r.stdout.contains('\n route\n  route:list            List registered routes\n'), r.stdout
	}
	for args in [['route:list', '--help'], ['route:list', '-help'], ['route:list', '-h'],
		['help', 'route:list']] {
		r := run_line(mut a, ...args)
		assert r.err == none
		assert r.stdout == routes_help, '${args}'
	}
}

// TestRouteListPrintsATable, with V's handler labels: V can't name a
// function, so a route's handler is Closure unless it is a view, a
// redirect or an Inertia page.
fn test_route_list_prints_a_table() {
	mut a := command_app([])
	r := run_line(mut a, 'route:list')
	assert r.err == none
	assert r.stdout == 'Method    URI                                   Name            Handler\n' +
		'GET|HEAD  /up                                                   health check\n' +
		'GET|HEAD  /users/{user}                         users.show      Closure\n' +
		'POST      /api/orders                                           Closure\n' +
		'ANY       /api/{fallback...}                                    Closure\n' +
		'ANY       /storage/private/local/{fallback...}  storage.local   Closure\n' +
		'ANY       /storage/{fallback...}                storage.public  Closure\n', r.stdout
}

// TestRouteListFiltersAndPrintsJSON and TestRouteListFiltersByMethodAndName.
fn test_route_list_filters_and_prints_json() {
	mut a := command_app([])
	mut r := run_line(mut a, 'route:list', '--json', '--path=/api/')
	assert r.stdout == '[{"domain":"","methods":["POST"],"uri":"/api/orders","name":"","handler":"Closure","middleware":[]},' +
		'{"domain":"","methods":[],"uri":"/api/{fallback...}","name":"","handler":"Closure","middleware":[]}]\n', r.stdout
	r = run_line(mut a, 'route:list', '--path=missing')
	assert r.err == none && r.stdout == '' && r.stderr == 'No routes found.\n'
	r = run_line(mut a, 'route:list', '--json', '--path=missing')
	assert r.stdout == '[]\n'
	for args, want in {
		'--method=post':              '/api/orders,/api/{fallback...},/storage/private/local/{fallback...},/storage/{fallback...}'
		'--method=HEAD':              '/up,/users/{user},/api/{fallback...},/storage/private/local/{fallback...},/storage/{fallback...}'
		'--name=users':               '/users/{user}'
		'--name=users|--method=POST': ''
		'-name|users':                '/users/{user}'
		'-method=post':               '/api/orders,/api/{fallback...},/storage/private/local/{fallback...},/storage/{fallback...}'
	} {
		mut line := ['route:list', '--json']
		line << args.split('|')
		listed := run_line(mut a, ...line)
		mut uris := []string{}
		for part in listed.stdout.split('"uri":"')[1..] {
			uris << part.all_before('"')
		}
		assert uris.join(',') == want, args
	}
}

// TestRouteListShowsEachRoutesMiddleware and TestRouteListShowsMoreAtEachVerbosity.
fn test_route_list_shows_each_routes_middleware() {
	mut a := command_app([])
	for flag in ['--middleware', '-v'] {
		r := run_line(mut a, 'route:list', flag, '--name=users')
		assert r.stdout.starts_with('Method    URI            Name        Handler\nGET|HEAD  /users/{user}  users.show  Closure\n                                     ⇂ '), r.stdout
		assert r.stdout.contains('StartSession'), r.stdout
	}
}

// GreetCommand greets someone, with an option that has a default.
struct GreetCommand {}

fn (g GreetCommand) name() string {
	return 'greet'
}

fn (g GreetCommand) description() string {
	return 'Greet someone'
}

fn (g GreetCommand) arguments() []console.Argument {
	return [console.Argument{
		name:        'NAME'
		description: 'Who to greet'
		required:    true
	}]
}

fn (g GreetCommand) flags(mut f console.Flags) {
	f.string_var('greeting', 'Hello', 'Greet with this `word`')
}

fn (g GreetCommand) run(ctx context.Context, mut c console.Console) ! {
	mut greeting := c.flag_string('greeting')
	if greeting.contains(' ') {
		return console.usage('`--greeting` must be one word, not `${greeting}`')
	}
	c.info('Greeting...')
	c.verbose('Using ' + greeting)
	if greeting == 'Goodbye' {
		return console.exit(3)
	}
	if c.confirm(ctx, 'Be friendly?', false)! {
		greeting += ' friend'
	}
	c.line(greeting + ', ' + c.args[0])
}

// TestEveryCommandAcceptsQuietVerboseAndNoInteraction.
fn test_every_command_accepts_quiet_verbose_and_no_interaction() {
	mut a := command_app([console.Command(GreetCommand{})])
	for args, want in {
		'greet|Taylor':                         ['Hello, Taylor\n', 'Greeting...\n']
		'greet|-q|Taylor':                      ['', '']
		'greet|Taylor|--verbose|--greeting=Hi': ['Hi, Taylor\n', 'Greeting...\nUsing Hi\n']
		'greet|-v|--|-Taylor':                  ['Hello, -Taylor\n', 'Greeting...\nUsing Hello\n']
	} {
		r := run_line(mut a, ...args.split('|'))
		assert r.err == none, args
		assert [r.stdout, r.stderr] == want, args
	}
	// With -n, a prompt takes its default even when someone could answer.
	mut c := answering_console('yes\n')
	assert run_with(mut a, mut c, ['greet', '-n', 'Taylor']).stdout == 'Hello, Taylor\n'
	c = answering_console('yes\n')
	assert run_with(mut a, mut c, ['greet', 'Taylor']).stdout == 'Hello friend, Taylor\n'
}

// TextInput is input piped to a command.
struct TextInput {
mut:
	data []u8
}

fn (mut r TextInput) read(mut buf []u8) !int {
	if r.data.len == 0 {
		return IError(os.Eof{})
	}
	n := copy(mut buf, r.data)
	r.data = r.data[n..].clone()
	return n
}

fn answering_console(input string) &console.Console {
	mut c := console.new(&TextInput{
		data: input.bytes()
	}, &console.Buffer{}, &console.Buffer{})
	return c
}

// TestGlobalOptionsWorkBeforeACommandAndSuppressHelp.
fn test_global_options_work_before_a_command_and_suppress_help() {
	mut a := command_app([console.Command(GreetCommand{})])
	for args, want in {
		'-v|greet|Taylor':    ['Hello, Taylor\n', 'Greeting...\nUsing Hello\n']
		'-q|greet|Taylor':    ['', '']
		'-q|--help':          ['', '']
		'greet|-q|--help':    ['', '']
		'greet|--help|-q':    ['', '']
	} {
		r := run_line(mut a, ...args.split('|'))
		assert r.err == none, args
		assert [r.stdout, r.stderr] == want, args
	}
	mut c := answering_console('yes\n')
	assert run_with(mut a, mut c, ['-n', 'greet', 'Taylor']).stdout == 'Hello, Taylor\n'
}

// TestACommandChoosesItsExitStatus.
fn test_a_command_chooses_its_exit_status() {
	mut a := command_app([console.Command(GreetCommand{})])
	r := run_line(mut a, 'greet', '--greeting', 'Goodbye', 'Taylor')
	err := r.err or { panic('greet succeeded') }
	assert exit_code(err) == 3
	assert printed_error(err) == none
}

// TestACommandReportsAUsageErrorWithItsUsage.
fn test_a_command_reports_a_usage_error_with_its_usage() {
	mut a := command_app([console.Command(GreetCommand{})])
	r := run_line(mut a, 'greet', '--greeting', 'Good day', 'Taylor')
	err := r.err or { panic('greet succeeded') }
	assert exit_code(err) == 2
	assert (printed_error(err) or { error('') }).msg() == '`--greeting` must be one word, not `Good day`\n\nUsage: app greet [OPTIONS] <NAME>\n\nFor more information, try `--help`.'
	assert r.stdout == '' && r.stderr == ''
}

// TestHelpListsACommandsOptionsAndDefaults.
fn test_help_lists_a_commands_options_and_defaults() {
	mut a := command_app([console.Command(GreetCommand{})])
	help := run_line(mut a, 'greet', '--help')
	assert help.stdout.starts_with('Greet someone\n\n' + 'Usage: app greet [OPTIONS] <NAME>\n\n' +
		'Arguments:\n  <NAME>\n          Who to greet\n\n' +
		'Options:\n      --greeting <WORD>\n          Greet with this word\n\n          [default: Hello]\n\n' +
		'  -q, --quiet\n'), help.stdout
	missing := run_line(mut a, 'greet')
	assert (printed_error(missing.err or { panic('greet ran') }) or { error('') }).msg() == 'missing required argument `<NAME>`\n\nUsage: app greet [OPTIONS] <NAME>\n\nFor more information, try `--help`.'
}

// LevelCommand prints the verbosity it runs at.
struct LevelCommand {}

fn (l LevelCommand) name() string {
	return 'level'
}

fn (l LevelCommand) description() string {
	return 'Print the verbosity'
}

fn (l LevelCommand) run(_ context.Context, mut c console.Console) ! {
	c.line('${int(c.verbosity)}')
}

// TestVerboseOptionsCount.
fn test_verbose_options_count() {
	mut a := command_app([console.Command(LevelCommand{})])
	for args, want in {
		'':                  0
		'-v':                1
		'--verbose|-v':      2
		'-vv':               2
		'-vvv':              3
		'-vv|-vv':           3
		'--verbose=2':       2
		'-v=3':              3
		'--verbose=0':       0
	} {
		mut line := ['level']
		if args != '' {
			line << args.split('|')
		}
		r := run_line(mut a, ...line)
		assert r.err == none, args
		assert r.stdout == '${want}\n', args
	}
	r := run_line(mut a, 'level', '--verbose=5')
	assert error_text(r).contains('a level from 0 to 3'), error_text(r)
}

// TestCacheClearEmptiesTheCache.
fn test_cache_clear_empties_the_cache() {
	mut a := command_app([])
	r := run_line(mut a, 'cache:clear')
	assert r.err == none
	assert r.stdout == ''
	assert r.stderr == 'Cache store `memory` only reaches this process, so other processes keep their entries.\n' +
		'Cache store `memory` cleared.\n'
}

// AliasedCommand runs by its aliases too.
struct AliasedCommand {
	name_   string
	names   []string
}

fn (c AliasedCommand) name() string {
	return c.name_
}

fn (c AliasedCommand) description() string {
	return 'Publish a post'
}

fn (c AliasedCommand) aliases() []string {
	return c.names
}

fn (c AliasedCommand) run(_ context.Context, mut con console.Console) ! {
	con.line('published')
}

// TestACommandRunsByItsAliases.
fn test_a_command_runs_by_its_aliases() {
	mut a := command_app([console.Command(AliasedCommand{'posts:publish', ['publish', 'p']})])
	for name in ['posts:publish', 'publish', 'p'] {
		r := run_line(mut a, name)
		assert r.err == none && r.stdout == 'published\n', name
	}
	assert run_line(mut a, 'help', 'publish').stdout.contains('Usage: app posts:publish [OPTIONS]\n\nAliases: publish, p\n')
	assert run_line(mut a, 'list').stdout.contains('Publish a post [aliases: publish, p]\n')

	_, problems := check_commands([], [
		console.Command(AliasedCommand{'posts:prune', ['migrate']}),
		AliasedCommand{'posts:archive', ['archive']},
		AliasedCommand{'posts:store', ['archive', 'posts:archive']},
		AliasedCommand{'archive', []},
	], builtin_commands())
	text := problems.join('\n')
	for want in ['the command posts:prune with the alias "migrate", which isn\'t a name of its own',
		'the command posts:store with the alias "archive", which isn\'t a name of its own',
		'the command posts:store with the alias "posts:archive", which isn\'t a name of its own',
		"a command named archive, which is another command's alias"] {
		assert text.contains(want), text
	}
}

// QuietCommand declares -q, which every command has.
struct QuietCommand {}

fn (q QuietCommand) name() string {
	return 'posts:hush'
}

fn (q QuietCommand) description() string {
	return ''
}

fn (q QuietCommand) flags(mut f console.Flags) {
	f.bool_var('q', false, '')
}

fn (q QuietCommand) run(_ context.Context, mut _ console.Console) ! {}

// TestCommandsThatCantBeAddedStopTheApplication.
fn test_commands_that_cant_be_added_stop_the_application() {
	new(Options{
		root:     '/nonexistent-laravel-root'
		commands: [
			console.Command(AliasedCommand{'migrate', []}),
			AliasedCommand{'posts:prune', []},
			AliasedCommand{'posts:prune', []},
			AliasedCommand{'posts publish', []},
			QuietCommand{},
		]
	}) or {
		for want in ["Options.commands has a command named migrate, which is one of Laravel's",
			'Options.commands has a command named posts:prune, which another command already has',
			'Options.commands has a command named "posts publish"',
			'the command posts:hush from Options.commands has the option -q, which every command has'] {
			assert err.msg().contains(want), err.msg()
		}
		return
	}
	assert false, 'the application started'
}

// PruneCommand deletes pages of drafts until it's told to stop, and traps
// SIGINT and SIGHUP to finish the page at hand first.
struct PruneCommand {
	pages chan bool
}

fn (p PruneCommand) name() string {
	return 'posts:prune'
}

fn (p PruneCommand) description() string {
	return 'Delete drafts'
}

fn (p PruneCommand) signals() []os.Signal {
	return [os.Signal.int, os.Signal.hup]
}

fn (p PruneCommand) run(ctx context.Context, mut c console.Console) ! {
	signals := c.signals or { return error('no signals') }
	mut cx := ctx
	done := cx.done()
	for {
		p.pages <- true
		select {
			sig := <-signals {
				c.info('Stopped on ${sig}.')
				return
			}
			_ := <-done {
				return cx.err()
			}
			10 * time.millisecond {}
		}
	}
}

// TestATrappedSignalReachesTheCommandInPlaceOfEndingItsContext.
fn test_a_trapped_signal_reaches_the_command_in_place_of_ending_its_context() {
	for sig in [os.Signal.int, os.Signal.hup] {
		pages := chan bool{}
		mut a := command_app([console.Command(PruneCommand{pages})])
		done := chan Ran{cap: 1}
		spawn fn [mut a, done] () {
			mut c := console.parse([])
			c.capture()
			mut failure := ?IError(none)
			a.call_line('app', ['posts:prune'], mut c, true, map[string]string{}) or {
				failure = err
			}
			done <- Ran{
				stderr: c.error_output()
				err:    failure
			}
		}()
		_ := <-pages
		C.kill(os.getpid(), int(sig))
		spawn fn [pages] () {
			for {
				_ := <-pages or { return }
			}
		}()
		r := <-done
		assert r.err == none, error_text(r)
		assert r.stderr == 'Stopped on ${sig}.\n'
	}
}

// StopCommand waits for its context to end.
struct StopCommand {
	started chan bool
	finish  bool
}

fn (s StopCommand) name() string {
	return 'posts:prune'
}

fn (s StopCommand) description() string {
	return ''
}

fn (s StopCommand) run(ctx context.Context, mut c console.Console) ! {
	s.started <- true
	mut cx := ctx
	done := cx.done()
	_ := <-done
	if s.finish {
		return
	}
	return cx.err()
}

// TestACommandsContextEndsWhenTheProcessIsToldToStop.
fn test_a_commands_context_ends_when_the_process_is_told_to_stop() {
	for finish in [false, true] {
		started := chan bool{cap: 1}
		mut a := command_app([console.Command(StopCommand{started, finish})])
		done := chan Ran{cap: 1}
		spawn fn [mut a, done] () {
			mut c := console.parse([])
			c.capture()
			mut failure := ?IError(none)
			a.call_line('app', ['posts:prune'], mut c, true, map[string]string{}) or {
				failure = err
			}
			done <- Ran{
				err: failure
			}
		}()
		_ := <-started
		C.kill(os.getpid(), int(os.Signal.int))
		r := <-done
		if finish {
			assert r.err == none
		} else {
			err := r.err or { panic('the command stopped without its status') }
			assert exit_code(err) == 130
			assert printed_error(err) == none
		}
	}
}
