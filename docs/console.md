# Console

- [Introduction](#introduction)
- [Writing Commands](#writing-commands)
    - [Generating Commands](#generating-commands)
    - [Command Structure](#command-structure)
    - [Registering Commands](#registering-commands)
- [Defining Input Expectations](#defining-input-expectations)
    - [Arguments](#arguments)
    - [Options](#options)
    - [Aliases](#aliases)
- [Command I/O](#command-io)
    - [Writing Output](#writing-output)
    - [Tables](#tables)
    - [Progress Bars and Spinners](#progress-bars-and-spinners)
    - [Prompting for Input](#prompting-for-input)
- [Exit Codes](#exit-codes)
- [Signal Handling](#signal-handling)
- [Long-Running Commands](#long-running-commands)
- [Built-in Commands](#built-in-commands)

<a name="introduction"></a>
## Introduction

Your application's binary is also its command line, as Artisan is
Laravel's. Run it with a command's name, and with `list` to see them all:

```sh
v run . list
v run . help migrate
v run . migrate --help
```

A deployed binary runs the same commands: `./example-app migrate`.

<a name="writing-commands"></a>
## Writing Commands

<a name="generating-commands"></a>
### Generating Commands

`make:command` writes a command into `commands/` and adds it to the list
in `commands/commands.v`:

```sh
v run . make:command SendEmails
```

<a name="command-structure"></a>
### Command Structure

A command is any type with a `name`, a `description` and a `run` method.
`run` receives the context, which carries the application, and the
console:

```v
module commands

import context
import laravel.console
import laravel.mail
import laravel.model
import models

pub struct SendEmails {}

pub fn (_ SendEmails) name() string {
	return 'mail:send'
}

pub fn (_ SendEmails) description() string {
	return 'Send a marketing email to a user'
}

pub fn (_ SendEmails) run(ctx context.Context, mut c console.Console) ! {
	user := model.find[models.User](ctx, c.args[0])!
	mail.to(user).send(ctx, Newsletter{})!
	c.success('Sent to ${user.email}.')
}
```

A command's result goes to standard output, and what it says about its
work to standard error, so its output can be piped.

<a name="registering-commands"></a>
### Registering Commands

Commands are listed in the `commands` option:

```v
pub fn all() []console.Command {
	return [
		console.Command(Inspire{}),
		SendEmails{},
	]
}
```

A command can't take a built-in command's name or another's, contain a
space, or declare an option every command has; any of these stops the
application with a message.

<a name="defining-input-expectations"></a>
## Defining Input Expectations

<a name="arguments"></a>
### Arguments

A command that takes positional arguments declares them with an
`arguments` method; `run` reads them from `c.args`:

```v
pub fn (_ SendEmails) arguments() []console.Argument {
	return [
		console.Argument{
			name:        'USER'
			description: 'The ID of the user'
			required:    true
		},
	]
}
```

`many: true` lets the last argument take several values.

<a name="options"></a>
### Options

Options are declared on `console.Flags` in a `flags` method, and read
with `flag_bool`, `flag_string`, `flag_int`, `flag_float` and
`flag_duration`:

```v
pub fn (_ SendEmails) flags(mut f console.Flags) {
	f.bool_var('queue', false, 'Queue the email instead of sending it')
	f.string_var('subject', 'News', 'The `subject` of the email')
	f.int_var('limit', 100, 'Send to at most this `many` users')
}

pub fn (_ SendEmails) run(ctx context.Context, mut c console.Console) ! {
	if c.flag_bool('queue') {
		// ...
	}
	subject := c.flag_string('subject')
	_ = subject
}
```

```sh
v run . mail:send 1 --queue --subject="Our news" --limit=10
```

Every command also takes `-q` (quiet), `-v`, `-vv` and `-vvv`
(verbosity), `-n` (no prompts) and `-h` (help), before or after its name.

<a name="aliases"></a>
### Aliases

An `aliases` method lists other names the command runs by.

<a name="command-io"></a>
## Command I/O

<a name="writing-output"></a>
### Writing Output

```v
c.line('A result, on standard output')
c.info('Something neutral')
c.success('Something worked')
c.step('Importing users')
c.warn('Something may need attention')
c.error('Something failed') // written even when quiet
c.note('Next steps', 'Run the queue worker.')
c.verbose('Detail from -v on')
c.markup('<fg=green;options=bold>Done</>')
```

`markup` renders inline style tags with ANSI color names, Tailwind shades
or hex colors, at the depth of color the terminal has.
`console.escape` makes dynamic text safe inside markup.

<a name="tables"></a>
### Tables

```v
c.table(['Name', 'Email'], [['Taylor', 'taylor@laravel.com'],
	['Abigail', 'abigail@laravel.com']])
```

A table wraps to the terminal's width.

<a name="progress-bars-and-spinners"></a>
### Progress Bars and Spinners

```v
mut bar := c.progress(users.len, 'Importing users')
for user in users {
	import_user(ctx, user)!
	bar.advance(1)
}
bar.finish('Imported.')

count := c.spin[int]('Counting', fn [ctx] () !int {
	return int(db.table('users').count(ctx)!)
})!
```

`progress_each` runs work on each item with a bar, and `progress_group`
shows several bars at once. On a terminal they redraw in place with the
command's other output above them; elsewhere they write only their last
message.

<a name="prompting-for-input"></a>
### Prompting for Input

```v
name := c.ask(ctx, 'What is your name?', console.default('Taylor'))!
password := c.secret(ctx, 'What is the password?')!
if c.confirm(ctx, 'Do you wish to continue?', false)! {
	// ...
}
role := c.choice(ctx, 'What is your role?', ['Member', 'Contributor', 'Owner'])!
```

`multi_choice`, and the typed `select_one` and `multi_select` over
`console.Item[T]`, pick from lists. Prompts take options: `default`,
`defaults`, `required()`, `placeholder`, `hint`, `searchable()`,
`validate`, `suggest`, `suggest_func` and `multiline()`.

On a terminal prompts draw in raw mode, with menus for the arrow keys; off
one they read lines; with nobody to answer (`-n`, or no terminal) they
take their defaults. A context that ends, or Ctrl+C, stops a prompt with
status 130.

<a name="exit-codes"></a>
## Exit Codes

A command that returns an error exits with status 1 and prints the error;
the error is reported. `console.exit(code)` chooses the status without a
report, and `console.usage(message)` is a usage mistake, which exits with
status 2 and prints the command's usage:

```v
if c.args.len == 0 {
	return console.usage('missing the user ID')
}
```

<a name="signal-handling"></a>
## Signal Handling

A first Ctrl+C or `SIGTERM` ends the command's context, so the work it
runs stops; a second ends the process. A command with a `signals` method
traps the signals it lists instead: they arrive on `c.signals` and the
command decides when to stop.

<a name="long-running-commands"></a>
## Long-Running Commands

A command with `long_running()` returning true runs until it's stopped,
as `queue:work` does: it isn't traced as one span, and with `with_ticks()`
returning true it runs the application's [ticks](background.md#ticks).

<a name="built-in-commands"></a>
## Built-in Commands

| Command | What it does |
| --- | --- |
| `serve` | Serve the application (the default) |
| `about`, `list`, `help`, `route:list` | Information |
| `key:generate` | Set `APP_KEY` in `.env` |
| `migrate`, `migrate:fresh`, `migrate:status`, `make:migration`, `schema:dump`, `db:seed`, `db:wipe` | The database |
| `make:command`, `make:job`, `vendor:publish` | Generators |
| `down`, `up` | Maintenance mode |
| `cache:clear`, `cache:prune` | The cache |
| `queue:work` and the `queue:*` commands | The queue |
| `schedule:run`, `schedule:work`, `schedule:list`, `schedule:clear-cache`, `schedule:interrupt` | The scheduler |
| `reverb:start` | The WebSocket server |
| `search:import`, `search:flush`, `search:index`, `search:delete-index` | Search indexes |
| `feature:purge` | Feature flag values |
| `workflow:list`, `workflow:show`, `workflow:retry`, `workflow:cancel`, `workflow:recover`, `workflow:prune` | Workflows |

Test a command with the test client's `command`; see
[Console Tests](console-tests.md).
