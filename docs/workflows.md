# Workflows

- [Introduction](#introduction)
- [Configuration](#configuration)
- [Defining Workflows](#defining-workflows)
    - [Steps](#steps)
    - [Retries and Failures](#retries-and-failures)
    - [Sleeping](#sleeping)
    - [Waiting for Input](#waiting-for-input)
    - [Running Steps Side by Side](#running-steps-side-by-side)
- [Starting Workflows](#starting-workflows)
- [Resuming Workflows](#resuming-workflows)
- [Managing Runs](#managing-runs)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

Workflows are processes that span hours or days and survive sleeps,
webhooks, deploys and worker restarts: onboarding a user over a week, a
checkout that waits for a payment, a document that waits for an approval.
`laravel.workflow` ports the Go port's durable workflows.

Each advance of a run is a queued job that calls the workflow's `handle`
from the top. Operations the run's journal already holds return what
they returned the first time, and the first one it doesn't hold runs. So
`handle` reads like ordinary code, and picks up where it left off.

<a name="configuration"></a>
## Configuration

`WORKFLOW_STORE` picks where runs are kept: `database` (the default) or
`memory` (the default in tests). `DB_WORKFLOW_CONNECTION` names the
database connection. Make the tables in a migration:

```v
fn create_workflow_tables(ctx context.Context) ! {
	workflow.create_tables(ctx)!
}
```

Workflows advance on the [queue](queues.md), so run a worker.

<a name="defining-workflows"></a>
## Defining Workflows

A workflow is a struct whose fields hold its input, with a `handle`
method:

```v
struct Checkout {
	order_id i64
}

fn (c Checkout) handle(mut run workflow.Run) !string {
	receipt := workflow.step[Receipt](mut run, 'charge card', fn [c] (ctx context.Context) !Receipt {
		return charge(ctx, c.order_id)
	}, tries: 5)!
	run.sleep(24 * time.hour)!
	run.do('ship', fn [c] (ctx context.Context) ! {
		ship(ctx, c.order_id)!
	})!
	return receipt.id
}
```

List each workflow in the `workflows` option:

```v
laravel.Options{
	workflows: [workflow.define_with_output[Checkout, string]()]
}
```

`workflow.define[W]()` lists a workflow without an output.

> [!WARNING]
> A sleep, a wait and a step's retry suspend the run by returning a
> `workflow.Suspended` error, which `handle` must pass on with `!`. Don't
> catch it.

<a name="steps"></a>
### Steps

A step is work whose result the journal keeps, such as a charge: once a
step succeeds, it never runs again for that run. `workflow.step[T]`
returns a value and `run.do` returns none. Give each step a name unique
within its workflow.

<a name="retries-and-failures"></a>
### Retries and Failures

A step takes `tries`, `backoff` and `timeout`. A step that runs out of
tries returns a `workflow.StepFailedError`, which the workflow may handle
to compensate; `workflow.fatal(err)` fails a step at once, without
retries.

<a name="sleeping"></a>
### Sleeping

```v
run.sleep(3 * 24 * time.hour)!
run.sleep_until(trial_ends)!
```

A sleeping run holds no worker.

<a name="waiting-for-input"></a>
### Waiting for Input

A token is a typed name a run waits on until something resumes it, such
as a webhook or a person's decision:

```v
fn decision(order_id i64) workflow.Token[Decision] {
	return workflow.token[Decision]('order-${order_id}-decision')
}

fn (c Checkout) handle(mut run workflow.Run) !string {
	decided := workflow.wait_within(mut run, decision(c.order_id), 3 * 24 * time.hour)!
	if !decided.ok {
		return 'expired'
	}
	// decided.value...
	return 'decided'
}
```

`wait_for` waits without a limit, `new_token` makes a token for this run
alone, and `inbox` reads every value sent to a token.

<a name="running-steps-side-by-side"></a>
### Running Steps Side by Side

`workflow.task` starts a step that runs beside the others, collected with
its `wait`.

<a name="starting-workflows"></a>
## Starting Workflows

```v
id := workflow.start(r, Checkout{
	order_id: 42
})!

id2 := workflow.on_queue('workflows').attribute('order', '42').start(r, Checkout{
	order_id: 42
})!
```

`start_once` starts a workflow only once for a key, `delay` and
`delay_until` start it later, and `purge_when_finished` deletes its
journal when it ends. A start inside a transaction waits for its commit.

<a name="resuming-workflows"></a>
## Resuming Workflows

```v
workflow.resume(r, decision(42), Decision{
	approved: true
})!
```

`workflow.resume_url` makes a signed URL that resumes a token with a
value, and `webhook_url` one that resumes it with what a service posts.
They are answered at `/_workflow/resume`, outside the web middleware, or
through a route of your own with `workflow.accept`.

<a name="managing-runs"></a>
## Managing Runs

```sh
v run . workflow:list --status=failed
v run . workflow:show <run-id>
v run . workflow:retry <run-id>
v run . workflow:cancel <run-id>
v run . workflow:recover
v run . workflow:prune
```

Runs dispatch `workflow.RunCompleted`, `RunFailed` and `RunCancelled`
events, call a workflow's `failed` method, and tag their log lines with
`workflow`, `workflow_run`, `step` and `attempt`.

<a name="testing"></a>
## Testing

`workflowtest.new` fakes starts, and `workflowtest.start` drives a run
step by step, with steps replaced and tokens resumed:

```v
fake := workflowtest.new(client.context(), workflowtest.Options{})
client.post('/checkout', {})
fake.assert_started[Checkout]()
```
