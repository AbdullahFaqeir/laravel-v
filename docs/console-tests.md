# Console Tests

- [Introduction](#introduction)
- [Success / Failure Expectations](#success--failure-expectations)
- [Output Expectations](#output-expectations)
- [Input Expectations](#input-expectations)
- [Signals](#signals)
- [Scheduled Tasks and Ticks](#scheduled-tasks-and-ticks)

<a name="introduction"></a>
## Introduction

The test client runs your console commands as you would type them, and
captures what they print.

<a name="success--failure-expectations"></a>
## Success / Failure Expectations

```v
fn test_console_command() {
	client := tests.new(laraveltest.Setup{})

	client.command('inspire').assert_successful()
	client.command('mail:send 1 --queue').assert_exit_code(0)
	client.command('mail:send').assert_failed()
}
```

Words are split on spaces, and quotes group them. `command_args` takes
the words as a list.

<a name="output-expectations"></a>
## Output Expectations

```v
client.command('migrate:status')
	.assert_successful()
	.assert_output_contains('create_users_table')
	.assert_output_missing('pending')
client.command('mail:send 99').assert_error_output_contains('No user 99')
```

`assert_no_output` checks that nothing was printed.

<a name="input-expectations"></a>
## Input Expectations

`laraveltest.answer` scripts a prompt's answer; the client checks that
every question is asked, in order, and every answer used:

```v
client.command('question', laraveltest.answer('What is your name?', 'Taylor Otwell'),
	laraveltest.answer('Which language do you prefer?', 'V')).assert_successful().assert_output_contains('Your name is Taylor Otwell and you prefer V.')
```

<a name="signals"></a>
## Signals

`laraveltest.signal` sends a trapped signal to a command that traps it:

```v
client.command('queue:listen', laraveltest.signal(os.Signal.term)).assert_successful()
```

<a name="scheduled-tasks-and-ticks"></a>
## Scheduled Tasks and Ticks

`client.tick(name)` runs a tick once, and `schedule:run` runs the due
scheduled tasks with the client's clock, which `travel` moves:

```v
client.travel_to(time.parse('2026-12-08 13:00:00')!)
client.command('schedule:run').assert_successful()
```
