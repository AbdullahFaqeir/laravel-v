# Processes

- [Introduction](#introduction)
- [Invoking Processes](#invoking-processes)
    - [Process Options](#process-options)
    - [Process Output](#process-output)
    - [Throwing Errors](#throwing-errors)
- [Asynchronous Processes](#asynchronous-processes)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

`laravel.process` runs external programs. Programs run with their
arguments as given, without a shell, in the application's root, with its
environment, and are killed after 60 seconds or when their context ends.

<a name="invoking-processes"></a>
## Invoking Processes

```v
result := process.run(r, 'git', ['log', '-1', '--format=%h'])!
println(result.output)

listing := process.shell(r, 'ls -la | head -5')! // a script, run with sh -c
```

The result has `exit_code`, `output`, `error_output`, `successful()` and
`failed()`.

<a name="process-options"></a>
### Process Options

Each option returns a new runner:

```v
result := process.dir('scripts').timeout(2 * time.minute).env('APP_MODE', 'import').run(r,
	'bash', ['import.sh'])!
```

| Option | What it does |
| --- | --- |
| `dir(path)` | The working directory |
| `timeout(d)`, `idle_timeout(d)` | Kill it after this long, or after this long without output |
| `env(name, value)`, `unset_env(name)`, `without_inheriting_env()` | Its environment |
| `input(text)` | Its standard input |
| `stdout(writer)`, `stderr(writer)` | Copy its output as it comes |
| `quietly()` | Keep no output |
| `ensure_successful()` | Fail when it exits with an error code |

<a name="process-output"></a>
### Process Output

`output` and `error_output` hold what the process wrote. To see output as
it comes, start it asynchronously and read its chunks.

<a name="throwing-errors"></a>
### Throwing Errors

A process that exits with an error code isn't an error by itself.
`ensure_successful()`, on the runner or the result, makes it one: an
`ExitError` with the end of its output. A timeout is a `TimeoutError`,
and a program that can't start a `StartError`.

<a name="asynchronous-processes"></a>
## Asynchronous Processes

`start` returns a running process at once:

```v
mut vite := process.start_shell(r, 'npm run dev')!
vite.wait_until(r, fn (chunk string) bool {
	return chunk.contains('ready')
})
// ...
vite.stop(5 * time.second)!
```

`next_chunk` and `chunks` read output as it arrives, `wait` waits for the
process to end, `signal` sends it a signal, and `stop` sends `SIGTERM`,
then `SIGKILL` after the grace. A process leads its own process group,
so stopping it reaches what it started.

<a name="testing"></a>
## Testing

`processtest.new` fakes the application's processes:

```v
fn test_deploys_pull_the_code() {
	client := tests.new(laraveltest.Setup{})
	mut fake := processtest.new(client.context())
	fake.respond('git pull *', processtest.Result{
		output: 'Already up to date.'
	}).prevent_stray_processes()

	client.command('deploy').assert_successful()

	fake.assert_ran('git pull origin main')
}
```

Patterns take `*`. `sequence`, `timed_out` and `failed_to_start` script
other outcomes, and `assert_ran_times`, `assert_not_ran`,
`assert_ran_in_order` and `assert_nothing_ran` check what ran.
