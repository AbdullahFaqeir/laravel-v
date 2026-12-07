module laravel

import context
import os
import strings
import sync.stdatomic
import laravel.console
import laravel.terminal

// The command line, as the Go port's command.go reads it: the command's
// name, its declared options with one dash or two, before or after its
// arguments, and the options every command has.

// GlobalOption is an option every command takes, which help lists apart
// from the command's own.
struct GlobalOption {
	short string
	long  string
	help  string
}

const global_options = [
	GlobalOption{'q', 'quiet', 'Show errors only'},
	GlobalOption{'v', 'verbose', 'Increase output detail (-v, -vv, -vvv)'},
	GlobalOption{'n', 'no-interaction', 'Use prompt defaults without asking questions'},
	GlobalOption{'h', 'help', 'Print help'},
]

fn is_global(name string) bool {
	return name in ['vv', 'vvv'] || global_options.any(it.short == name || it.long == name)
}

// is_help reports whether an argument asks for help: -h, -help or --help.
fn is_help(arg string) bool {
	return arg in ['-h', '-help', '--help']
}

// split_option splits an option such as --verbose=2 into its name, its
// value, and whether it has one.
fn split_option(arg string) (string, string, bool) {
	mut name := arg.trim_string_left('-')
	if arg.starts_with('--') {
		name = arg[2..]
	} else if arg.starts_with('-') {
		name = arg[1..]
	}
	if i := name.index('=') {
		return name[..i], name[i + 1..], true
	}
	return name, '', false
}

// option_name returns an option as the command line writes it: -f for a
// one-letter option, and --force for the others.
fn option_name(name string) string {
	return if name.len == 1 { '-' + name } else { '--' + name }
}

// command_name returns the command args name, and args without it. The
// name is the first argument that isn't an option, or help when -h comes
// first. Before it only the options every command takes may come, so
// args that name no command, or give the command's own option or -- first,
// run serve.
fn command_name(args []string) (string, []string) {
	for i, arg in args {
		if is_help(arg) || !arg.starts_with('-') {
			mut rest := args[..i].clone()
			rest << args[i + 1..]
			return if is_help(arg) { 'help' } else { arg }, rest
		}
		name, _, _ := split_option(arg)
		if !is_global(name) {
			break
		}
	}
	return 'serve', args.clone()
}

// UsageMistake is a mistake on the command line, for which the command
// exits with status 2: its message, the usage line when there is one, and
// the pointer to help.
struct UsageMistake {
	Error
	message string
	usage   string
}

fn (e UsageMistake) msg() string {
	mut text := e.message
	if e.usage != '' {
		text += '\n\nUsage: ' + e.usage
	}
	return text + '\n\nFor more information, try `--help`.'
}

fn usage_error(message string, usage string) IError {
	return console.ExitError{
		code: 2
		err:  UsageMistake{
			message: message
			usage:   usage
		}
	}
}

fn unknown_command(program string, name string) IError {
	return usage_error('unknown command `${name}`', '${program} [OPTIONS] <COMMAND>')
}

// reject_arguments is the usage error, with the command's usage line, for
// arguments it can't run with.
fn reject_arguments(program string, cmd console.Command, message string) IError {
	return usage_error(message, usage_line(program, cmd, .plain))
}

fn arguments_of(cmd console.Command) []console.Argument {
	if cmd is console.WithArguments {
		return cmd.arguments()
	}
	return []
}

fn aliases_of(cmd console.Command) []string {
	if cmd is console.Aliased {
		return cmd.aliases()
	}
	return []
}

// declare returns the command's options with the ones every command
// takes.
fn declare(cmd console.Command) &console.Flags {
	mut flags := &console.Flags{}
	if cmd is console.Flagged {
		cmd.flags(mut flags)
	}
	for name in ['q', 'quiet', 'n', 'no-interaction'] {
		flags.bool_var(name, false, '')
	}
	for name in ['v', 'verbose', 'vv', 'vvv'] {
		flags.func_var(name, '', fn (value string) ! {
			if _ := console.parse_bool(value) {
				return
			}
			level := value.int()
			if level.str() != value || level < 0 || level > 3 {
				return error('give no value, or a level from 0 to 3')
			}
		})
	}
	return flags
}

// counter_flags are the -v options and the level each adds when given
// without a value.
const counter_flags = {
	'v':       1
	'verbose': 1
	'vv':      2
	'vvv':     3
}

fn is_bool_flag(f console.Flag) bool {
	return f.is_bool() || f.name in counter_flags
}

// Parsed is a command line read for a command.
struct Parsed {
	args          []string
	help          bool
	quiet         bool
	verbose       int
	no_interaction bool
	options       map[string]string
	repeated      map[string][]string
}

// parse reads args for cmd: its options, the global ones, and the
// arguments that aren't options. Options take one dash or two, as Go's
// flag package reads them, and may come before or after the arguments;
// everything after -- is an argument.
fn parse(program string, cmd console.Command, flags &console.Flags, args []string) !Parsed {
	mut rest := []string{}
	mut options := map[string]string{}
	mut repeated := map[string][]string{}
	mut verbose := 0
	mut quiet := false
	mut no_interaction := false
	mut i := 0
	for i < args.len {
		arg := args[i]
		if arg == '--' {
			rest << args[i + 1..]
			break
		}
		if is_help(arg) {
			// -q after -h still quiets the help.
			for trailing in args[i + 1..] {
				if trailing == '--' {
					break
				}
				if !trailing.starts_with('-') || trailing == '-' {
					continue
				}
				name, value, has := split_option(trailing)
				if name in ['q', 'quiet'] {
					quiet = console.parse_bool(if has { value } else { 'true' }) or { quiet }
				}
			}
			return Parsed{
				help:  true
				quiet: quiet
			}
		}
		if !arg.starts_with('-') || arg == '-' {
			rest << arg
			i++
			continue
		}
		name, given, has := split_option(arg)
		flag := flags.lookup(name) or {
			return reject_arguments(program, cmd, 'unexpected argument `${arg.all_before('=')}`')
		}
		mut value := given
		if is_bool_flag(flag) && !has {
			value = 'true'
		} else if !has && (i + 1 == args.len || args[i + 1].starts_with('-')) {
			return usage_error('argument `${option_name(name)}` requires a value', '')
		} else if !has {
			i++
			value = args[i]
		}
		flag.set(value) or {
			return usage_error('invalid value `${value}` for `${option_name(name)}`\n${err.msg()}',
				'')
		}
		if step := counter_flags[name] {
			if given_bool := console.parse_bool(value) {
				if given_bool {
					verbose += step
				}
			} else {
				verbose = value.int()
			}
		} else if name in ['q', 'quiet'] {
			quiet = console.parse_bool(value) or { false }
		} else if name in ['n', 'no-interaction'] {
			no_interaction = console.parse_bool(value) or { false }
		} else {
			options[name] = value
			repeated[name] << value
		}
		i++
	}
	described := arguments_of(cmd)
	required := described.filter(it.required).len
	many := described.len > 0 && described.last().many
	if rest.len < required {
		return reject_arguments(program, cmd, 'missing required argument `<${described[rest.len].name}>`')
	}
	if rest.len > described.len && !many {
		return reject_arguments(program, cmd, 'unexpected argument `${rest[described.len]}`')
	}
	return Parsed{
		args:           rest
		quiet:          quiet
		verbose:        verbose
		no_interaction: no_interaction
		options:        options
		repeated:       repeated
	}
}

// usage_line returns the command's usage, such as app make:migration
// [OPTIONS] <NAME>.
fn usage_line(program string, cmd console.Command, colors terminal.Colors) string {
	mut line := terminal.Tone.accent.paint('${program} ${cmd.name()}', colors) + ' ' +
		terminal.Tone.muted.paint('[OPTIONS]', colors)
	for argument in arguments_of(cmd) {
		line += ' ' + terminal.Tone.muted.paint(argument_name(argument), colors)
	}
	return line
}

// argument_name returns an argument as usage shows it: <NAME> when it is
// required, [NAME] when it isn't, and with ... when it takes many.
fn argument_name(argument console.Argument) string {
	mut name := if argument.required { '<${argument.name}>' } else { '[${argument.name}]' }
	if argument.many {
		name += '...'
	}
	return name
}

// command_help returns the command's help: its description, usage,
// arguments and options, each option's help on a line below it.
fn command_help(program string, cmd console.Command, flags &console.Flags, colors terminal.Colors) string {
	heading := fn [colors] (text string) string {
		return terminal.bold(text, colors)
	}
	accent := fn [colors] (text string) string {
		return terminal.Tone.accent.paint(text, colors)
	}
	mut b := strings.new_builder(512)
	b.write_string('${cmd.description()}\n\n${heading('Usage:')} ${usage_line(program, cmd,
		colors)}\n\n')
	names := aliases_of(cmd)
	if names.len > 0 {
		b.write_string('${heading('Aliases:')} ${names.join(', ')}\n\n')
	}
	described := arguments_of(cmd)
	if described.len > 0 {
		b.write_string(heading('Arguments:') + '\n')
		for argument in described {
			b.write_string('  ${terminal.Tone.muted.paint(argument_name(argument), colors)}\n          ${argument.description}\n\n')
		}
	}
	b.write_string(heading('Options:') + '\n')
	for f in flags.sorted() {
		if is_global(f.name) {
			continue
		}
		value, help_text := f.unquote_usage()
		mut name := if f.name.len == 1 {
			'  ' + accent(option_name(f.name))
		} else {
			'      ' + accent(option_name(f.name))
		}
		if !f.is_bool() && value != '' {
			name += ' ' + terminal.Tone.muted.paint('<${value.to_upper()}>', colors)
		}
		mut help := help_text
		if f.default_value !in ['', '0', 'false', '0s', '[]'] {
			help += '\n\n          [default: ${f.default_value}]'
		}
		b.write_string('${name}\n          ${help}\n\n')
	}
	for i, option in global_options {
		b.write_string('  ${accent('-' + option.short)}, ${accent('--' + option.long)}\n          ${option.help}')
		if i < global_options.len - 1 {
			b.write_string('\n\n')
		}
	}
	return b.str()
}

// listing returns the commands' listing, which help and list show: the
// commands without a namespace first, then each namespace's under its
// name, in alphabetical order.
fn listing(program string, commands []console.Command, colors terminal.Colors) string {
	namespace := fn (cmd console.Command) string {
		name := cmd.name()
		return if name.contains(':') { name.all_before(':') } else { '' }
	}
	mut sorted := commands.clone()
	sorted.sort_with_compare(fn [namespace] (a &console.Command, b &console.Command) int {
		na, nb := namespace(*a), namespace(*b)
		if na != nb {
			return if na < nb { -1 } else { 1 }
		}
		x, y := (*a).name(), (*b).name()
		return if x < y {
			-1
		} else if x > y {
			1
		} else {
			0
		}
	})
	mut options := []string{}
	mut width := 0
	for option in global_options {
		text := '-${option.short}, --${option.long}'
		options << text
		if text.len > width {
			width = text.len
		}
	}
	for cmd in commands {
		if cmd.name().len > width {
			width = cmd.name().len
		}
	}
	heading := fn [colors] (text string) string {
		return terminal.bold(text, colors)
	}
	accent := fn [colors] (text string) string {
		return terminal.Tone.accent.paint(text, colors)
	}
	muted := fn [colors] (text string) string {
		return terminal.Tone.muted.paint(text, colors)
	}
	pad := fn [width] (text string) string {
		return text + ' '.repeat(if width > text.len { width - text.len } else { 0 })
	}
	mut b := strings.new_builder(2048)
	b.write_string('Laravel for V\n\n${heading('Usage:')} ${accent(program)} ${muted('[OPTIONS]')} ${muted('<COMMAND>')}\n\n${heading('Options:')}')
	for i, option in global_options {
		b.write_string('\n  ${accent(pad(options[i]))}  ${option.help}')
	}
	b.write_string('\n\n' + heading('Commands:'))
	mut previous := ''
	for cmd in sorted {
		group := namespace(cmd)
		if group != previous {
			b.write_string('\n\n' + heading(' ' + group))
			previous = group
		}
		b.write_string('\n  ${accent(pad(cmd.name()))}  ${cmd.description()}')
		names := aliases_of(cmd)
		if names.len > 0 {
			b.write_string(' [aliases: ${names.join(', ')}]')
		}
	}
	return b.str()
}

// bad_name reports whether a name can't be typed as a command, such as
// one with a space.
fn bad_name(name string) bool {
	return name == '' || name.contains_any(' \t') || name.starts_with('-')
}

// find_command returns the command that name or one of its aliases names.
fn find_command(commands []console.Command, name string) ?console.Command {
	for cmd in commands {
		if cmd.name() == name || name in aliases_of(cmd) {
			return cmd
		}
	}
	return none
}

// check_flags reports a command that declares an option every command has.
fn check_flags(cmd console.Command, from string) []string {
	name := cmd.name()
	mut flags := &console.Flags{}
	if cmd is console.Flagged {
		cmd.flags(mut flags)
	}
	mut problems := []string{}
	for f in flags.sorted() {
		if is_global(f.name) {
			problems << 'laravel: the command ${name} from ${from} has the option ${option_name(f.name)}, which every command has: give it another name'
		}
	}
	return problems
}

// check_commands returns the commands of the packages and the
// application, with the application's in place of a package's of the
// same name, and the problems with those that can't be added.
fn check_commands(packages []console.Command, application []console.Command, builtin []console.Command) ([]console.Command, []string) {
	mut commands := []console.Command{}
	mut problems := []string{}
	mut from_packages := 0
	for round, list in [packages, application] {
		from := if round == 0 { 'a package' } else { 'Options.commands' }
		for i, cmd in list {
			name := cmd.name()
			mut at := -1
			for j, other in commands {
				if other.name() == name {
					at = j
				}
			}
			// The application's commands replace a package's, but not
			// each other.
			mut replace := false
			if round == 1 {
				replace = commands[..from_packages].any(it.name() == name)
					&& !list[..i].any(it.name() == name)
			}
			if bad_name(name) {
				problems << 'laravel: ${from} has a command named ${quote_name(name)}: give it a name without spaces, such as posts:prune'
				continue
			}
			if _ := find_command(builtin, name) {
				problems << "laravel: ${from} has a command named ${name}, which is one of Laravel's: give it another name"
				continue
			}
			if at >= 0 && !replace {
				problems << 'laravel: ${from} has a command named ${name}, which another command already has'
				continue
			}
			if at < 0 {
				if _ := find_command(commands, name) {
					problems << "laravel: ${from} has a command named ${name}, which is another command's alias"
					continue
				}
			}
			mut taken := []string{}
			mut all := builtin.clone()
			all << commands
			for alias in aliases_of(cmd) {
				other_name := if other := find_command(all, alias) { other.name() } else { '' }
				if alias == name || bad_name(alias) || (other_name != '' && other_name != name) {
					taken << "laravel: ${from} has the command ${name} with the alias ${quote_name(alias)}, which isn't a name of its own: give it another alias"
				}
			}
			if taken.len > 0 {
				problems << taken
				continue
			}
			flag_problems := check_flags(cmd, from)
			if flag_problems.len > 0 {
				problems << flag_problems
				continue
			}
			if at >= 0 {
				commands[at] = cmd
			} else {
				commands << cmd
			}
		}
		if round == 0 {
			from_packages = commands.len
		}
	}
	return commands, problems
}

// quote_name quotes a name as Go's %q does.
fn quote_name(name string) string {
	return '"' + name.replace('\\', '\\\\').replace('"', '\\"').replace('\t', '\\t') + '"'
}

// program_name is the name the process runs by, as help and usage show
// it.
fn program_name() string {
	return os.base(os.args[0] or { 'app' })
}

// exit_code returns the status a command that failed with err exits with.
pub fn exit_code(err IError) int {
	if err is console.ExitError {
		return err.code
	}
	return 1
}

// printed_error returns what the console prints for a command's failure:
// an exit's error, or nothing for an exit without one.
pub fn printed_error(err IError) ?IError {
	if err is console.ExitError {
		return err.err
	}
	return err
}

fn context_ended(ctx context.Context) bool {
	mut cx := ctx
	return !(cx.err() is none)
}

// Listening is how a command's signals are handled while it runs.
@[heap]
struct Listening {
mut:
	previous  map[int]os.SignalHandler
	signals   []os.Signal
	ended     &stdatomic.AtomicVal[bool] = stdatomic.new_atomic(false)
	listening bool
	cancel    context.CancelFn = unsafe { nil }
}

// signalled reports whether a signal ended the command's context.
fn (l &Listening) signalled() bool {
	if !l.listening {
		return false
	}
	mut ended := l.ended
	return ended.load()
}

// stop puts back the handlers the process had.
fn (mut l Listening) stop() {
	if !l.listening {
		return
	}
	for sig in l.signals {
		if previous := l.previous[int(sig)] {
			os.signal_opt(sig, previous) or {}
		}
	}
	l.listening = false
	if !isnil(l.cancel) {
		cancel := l.cancel
		cancel()
	}
}

// listen_for_signals returns the command's context, which ends when the
// process gets SIGINT or SIGTERM, unless the command traps it; a second
// one ends the process at once. The signals the command traps reach the
// console's signals.
fn listen_for_signals(ctx context.Context, cmd console.Command, mut c console.Console) (context.Context, Listening) {
	mut trapped := []os.Signal{}
	if cmd is console.Trapping {
		trapped = cmd.signals()
	}
	stopping := [os.Signal.int, os.Signal.term].filter(it !in trapped)
	mut parent := ctx
	signalled, cancel := context.with_cancel(mut parent)
	mut listening := Listening{
		listening: true
		cancel:    cancel
	}
	mut ended := listening.ended
	for sig in stopping {
		previous := os.signal_opt(sig, fn [cancel, mut ended] (sig os.Signal) {
			if ended.load() {
				// A second signal ends the process.
				exit(128 + int(sig))
			}
			ended.store(true)
			cancel()
		}) or { continue }
		listening.previous[int(sig)] = previous
		listening.signals << sig
	}
	if trapped.len > 0 {
		received := chan os.Signal{cap: 8}
		c.signals = received
		for sig in trapped {
			previous := os.signal_opt(sig, fn [received] (sig os.Signal) {
				select {
					received <- sig {}
					else {}
				}
			}) or { continue }
			listening.previous[int(sig)] = previous
			listening.signals << sig
		}
	}
	return signalled, listening
}
