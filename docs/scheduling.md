# Task Scheduling

- [Introduction](#introduction)
- [Defining Schedules](#defining-schedules)
    - [Scheduling Commands](#scheduling-commands)
    - [Scheduling Functions](#scheduling-functions)
    - [Scheduling Queued Jobs](#scheduling-queued-jobs)
    - [Scheduling Shell Commands](#scheduling-shell-commands)
    - [Schedule Frequency Options](#schedule-frequency-options)
    - [Constraints](#constraints)
    - [Preventing Task Overlaps](#preventing-task-overlaps)
    - [Running Tasks on One Server](#running-tasks-on-one-server)
    - [Sub-Minute Tasks](#sub-minute-tasks)
- [Running the Scheduler](#running-the-scheduler)
- [Task Output and Hooks](#task-output-and-hooks)
- [Events](#events)

<a name="introduction"></a>
## Introduction

In the past, you may have written a cron entry for each task you needed
to schedule on your server. The scheduler lets you define your schedule
in your application, with one cron entry on the server.

<a name="defining-schedules"></a>
## Defining Schedules

The `schedule` option lists the tasks. The starter's are in
`commands/schedule.v`:

```v
pub fn scheduled(mut s schedule.Schedule) {
	s.command('inspire').hourly()
	s.call('prune-sessions', prune_sessions).daily()
}
```

```v
laravel.Options{
	schedule: commands.scheduled
}
```

`schedule:list` shows each task and its next run:

```sh
v run . schedule:list
```

<a name="scheduling-commands"></a>
### Scheduling Commands

```v
s.command('emails:send Taylor --force').daily()
s.command('emails:send', 'Abigail Otwell').daily_at('13:00')
```

A command runs in the scheduler's process, as a unit of work of its own.
A task naming a command the application doesn't have stops the
application when it starts.

<a name="scheduling-functions"></a>
### Scheduling Functions

`call` runs a function, named for logs and `schedule:list`:

```v
s.call('prune-sessions', fn (ctx context.Context) ! {
	db.table('sessions').where_lt('last_activity', time.now().add(-24 * time.hour).unix()).delete(ctx)!
}).hourly()
```

<a name="scheduling-queued-jobs"></a>
### Scheduling Queued Jobs

`schedule.job` dispatches a job on schedule:

```v
schedule.job(mut s, jobs.PruneUploads{}).on_queue('maintenance').weekly()
```

<a name="scheduling-shell-commands"></a>
### Scheduling Shell Commands

```v
s.exec('node', 'scripts/report.js').weekly_on(1, '08:00') // a program with arguments
s.shell('rm -rf storage/tmp/*').daily()                   // a script run with sh -c
```

<a name="schedule-frequency-options"></a>
### Schedule Frequency Options

| Method | Description |
| --- | --- |
| `cron('* * * * *')` | Run on a custom cron schedule |
| `every_minute()`, `every_two_minutes()` ... `every_thirty_minutes()` | Every so many minutes |
| `hourly()`, `hourly_at(17)` | Every hour, at a minute past it |
| `every_two_hours()` ... `every_six_hours()` | Every so many hours |
| `daily()`, `daily_at('13:00')` | Every day, at a time |
| `twice_daily(1, 13)`, `twice_daily_at(1, 13, 15)` | Twice a day |
| `weekly()`, `weekly_on(1, '8:00')` | Every week, on a day (0 is Sunday) |
| `monthly()`, `monthly_on(4, '15:00')`, `twice_monthly(1, 16, '13:00')`, `last_day_of_month('15:00')` | Every month |
| `quarterly()`, `quarterly_on(4, '14:00')` | Every quarter |
| `yearly()`, `yearly_on(6, 1, '17:00')` | Every year |

Combine a frequency with days: `weekdays()`, `weekends()`, `mondays()` to
`sundays()`, `days(1, 3)` and `days_of_month(1, 15)`. Times are in UTC.

<a name="constraints"></a>
### Constraints

```v
s.command('emails:send').daily().environments('production')
s.command('reports:build').hourly().between('7:00', '22:00')
s.command('reports:build').hourly().unless_between('23:00', '4:00')
s.command('emails:send').daily().when(fn (ctx context.Context) !bool {
	return feature.active(ctx, features.newsletter)
})
```

`skip` is the opposite of `when`.

<a name="preventing-task-overlaps"></a>
### Preventing Task Overlaps

By default a task runs even when its last run hasn't finished.
`without_overlapping()` skips a run while the last one holds its lock,
which lives in the cache; `schedule:clear-cache` releases stale locks.

<a name="running-tasks-on-one-server"></a>
### Running Tasks on One Server

When several servers run the scheduler, `on_one_runner()` lets only the
first to claim a run's lock in the shared cache run it:

```v
s.call('sync-prices', sync_prices).hourly().on_one_runner()
```

<a name="sub-minute-tasks"></a>
### Sub-Minute Tasks

```v
s.call('sync-prices', sync_prices).every_ten_seconds()
```

`every_second()` to `every_thirty_seconds()` repeat within each minute.
`schedule:interrupt` stops the running minute's repeats, as after a
deploy.

<a name="running-the-scheduler"></a>
## Running the Scheduler

Add one cron entry that runs `schedule:run` every minute:

```text
* * * * * cd /path-to-your-project && ./example-app schedule:run >> /dev/null 2>&1
```

During development, `schedule:work` runs the scheduler in the foreground
every minute:

```sh
v run . schedule:work
```

<a name="task-output-and-hooks"></a>
## Task Output and Hooks

```v
s.command('emails:send').daily().send_output_to('storage/logs/emails.log')
s.command('emails:send').daily().append_output_to('storage/logs/emails.log')

s.command('emails:send').daily().before(fn (ctx context.Context) ! {
	// The task is about to run...
}).on_failure(fn (ctx context.Context, result schedule.Result) ! {
	// The task failed...
})
```

`after`, `on_success` and `on_failure` receive the run's result. Each run
logs with `task=<name>`.

<a name="events"></a>
## Events

The scheduler dispatches `schedule.TaskStarting`, `TaskFinished`,
`TaskSkipped` and `TaskFailed` [events](events.md).
