module laravel

import context
import time
import laravel.config
import laravel.console
import laravel.date
import laravel.db
import laravel.jinja
import laravel.log
import laravel.terminal
import laravel.workflow

// workflows registers the package's workflows, alongside
// Options.workflows.
pub fn (mut r Registrar) workflows(definitions ...workflow.Definition) {
	r.workflows << definitions
}

// workflow_store registers a workflow store by name, for WORKFLOW_STORE to
// name.
pub fn (mut r Registrar) workflow_store(name string, store workflow.Store) {
	if r.store_name_problem('workflow', name, ['database', 'memory'], name in r.workflow_stores) {
		return
	}
	r.workflow_stores[name] = store
}

// app_workflows returns the application's workflows, kept in its own
// store, or else in the store that WORKFLOW_STORE names. A database store
// on an application without a database fails on its first use, as the Go
// port's does.
fn app_workflows(cfg &config.Config, settings db.Settings, definitions []workflow.Definition, packages map[string]workflow.Store, own ?workflow.Store, logger &log.Logger) (&workflow.Workflows, []string) {
	name := cfg.workflow.store
	mut problems := []string{}
	mut store := workflow.Store(workflow.new_memory_store())
	if s := own {
		store = s
	} else if s := packages[name] {
		store = s
	} else if name == 'memory' || (name == '' && cfg.app.env == config.testing) {
		store = workflow.new_memory_store()
	} else if name == 'database' || name == '' {
		connection := cfg.workflow.connection
		if connection != '' && connection !in settings.connections {
			problems << 'laravel: DB_WORKFLOW_CONNECTION is set to "${connection}", which isn\'t a connection in config.database.connections'
		}
		store = workflow.new_database_store(connection)
	} else {
		mut names := ['database', 'memory']
		mut theirs := packages.keys()
		theirs.sort()
		names << theirs
		listed := names[..names.len - 1].join(', ') + ', or ' + names.last()
		problems << 'laravel: WORKFLOW_STORE is set to "${name}", which isn\'t a workflow store: use ${listed}, or set Options.workflow_store to a store of your own'
	}
	workflows := workflow.new(workflows: definitions, store: store, logger: logger.in_package('laravel/workflow')) or {
		problems << err.msg().split('\n')
		workflow.new(store: store, logger: logger.in_package('laravel/workflow')) or { panic(err) }
	}
	return workflows, problems
}

fn workflow_builtins() []Builtin {
	return [
		Builtin{'workflow:list', 'List workflow runs, newest first (--status, --name, --attribute=name=value, --limit=50, --json)'},
		Builtin{'workflow:show', 'Show a workflow run with its steps (ID: the run\'s ID; --json)'},
		Builtin{'workflow:retry', 'Continue failed workflow runs from the step that failed (ID...: the IDs of the failed runs)'},
		Builtin{'workflow:cancel', 'Cancel workflow runs, by ID or by a filter (ID...; --status, --name, --attribute, --limit, --reason, --force)'},
		Builtin{'workflow:recover', 'Wake overdue workflow runs'},
		Builtin{'workflow:prune', 'Delete old workflow runs (--hours=24: delete runs that finished more than this many hours ago)'},
	]
}

// WorkflowSelection is which runs workflow:list and workflow:cancel
// select.
struct WorkflowSelection {
	status     ?workflow.Status
	name       string
	attributes map[string]string
	limit      int
}

fn workflow_selection(c &console.Console) !WorkflowSelection {
	mut status := ?workflow.Status(none)
	if c.has_option('status') {
		status = workflow.parse_status(c.option('status', '')) or {
			return error('invalid value "${c.option('status', '')}" for flag -status: expected pending, running, waiting, completed, failed, or cancelled')
		}
	}
	mut attributes := map[string]string{}
	for given in c.option_values('attribute') {
		if !given.contains('=') {
			return error('invalid value "${given}" for flag -attribute: expected `name=value`')
		}
		attributes[given.all_before('=')] = given.all_after_first('=')
	}
	limit_text := c.option('limit', '50')
	limit := limit_text.int()
	if limit.str() != limit_text {
		return error('invalid value "${limit_text}" for flag -limit: parse error')
	}
	return WorkflowSelection{
		status:     status
		name:       c.option('name', '')
		attributes: attributes
		limit:      limit
	}
}

fn (s WorkflowSelection) empty() bool {
	return s.status == none && s.name == '' && s.attributes.len == 0
}

fn (s WorkflowSelection) filter() workflow.Filter {
	return workflow.Filter{
		status:     s.status
		workflow:   s.name
		attributes: s.attributes
		limit:      if s.limit < 1 { 1 } else { s.limit }
	}
}

fn no_workflow_run(id string) string {
	return 'no workflow run has the ID `${id}`'
}

fn local_time(t time.Time) string {
	return t.local().format_ss()
}

// workflow_command runs the workflow:* commands, and returns their exit
// code.
fn (a &Application) workflow_command(name string, ctx context.Context, mut c console.Console) int {
	match name {
		'workflow:list' { return workflow_list(ctx, mut c) or { failed_command(mut c, err) } }
		'workflow:show' { return workflow_show(ctx, mut c) or { failed_command(mut c, err) } }
		'workflow:retry' { return workflow_retry(ctx, mut c) or { failed_command(mut c, err) } }
		'workflow:cancel' { return workflow_cancel(ctx, mut c) or { failed_command(mut c, err) } }
		'workflow:recover' { return workflow_recover(ctx, mut c) or { failed_command(mut c, err) } }
		'workflow:prune' { return workflow_prune(ctx, mut c) or { failed_command(mut c, err) } }
		else { return failed_command(mut c, error('unknown command ${name}')) }
	}
}

fn failed_command(mut c console.Console, err IError) int {
	c.error(err.msg())
	return 1
}

fn workflow_list(ctx context.Context, mut c console.Console) !int {
	selection := workflow_selection(c)!
	mut store := workflow.from(ctx).store()
	runs := store.list(ctx, selection.filter())!
	if c.has_option('json') {
		mut listed := []jinja.Value{}
		for run in runs {
			mut m := jinja.new_value_map()
			m.insert(jinja.from_str('id'), jinja.from_str(run.id))
			m.insert(jinja.from_str('workflow'), jinja.from_str(run.workflow))
			m.insert(jinja.from_str('status'), jinja.from_str(run.status.str()))
			mut attributes := jinja.new_value_map()
			mut names := run.attributes.keys()
			names.sort()
			for n in names {
				attributes.insert(jinja.from_str(n), jinja.from_str(run.attributes[n]))
			}
			m.insert(jinja.from_str('attributes'), jinja.from_map(attributes))
			if !run.status.ended() && !workflow.is_zero(run.wake_at) {
				m.insert(jinja.from_str('wake_at'), jinja.from_str(workflow.rfc3339(run.wake_at)))
			}
			m.insert(jinja.from_str('created_at'), jinja.from_str(workflow.rfc3339(run.created_at)))
			if !workflow.is_zero(run.finished_at) {
				m.insert(jinja.from_str('finished_at'), jinja.from_str(workflow.rfc3339(run.finished_at)))
			}
			listed << jinja.from_map(m)
		}
		c.line(jinja.marshal(jinja.from_seq(listed))!)
		return 0
	}
	if runs.len == 0 {
		c.info('No workflow runs found.')
		return 0
	}
	builtin_table(mut c, ['ID', 'Workflow', 'Status', 'Started at'], runs.map([it.id, job_label(it.workflow),
		it.status.str(), local_time(it.created_at)]))
	return 0
}

fn workflow_show(ctx context.Context, mut c console.Console) !int {
	if c.args.len == 0 {
		return error('missing required argument `ID`: the run\'s ID')
	}
	id := workflow.RunID(c.args[0])
	mut store := workflow.from(ctx).store()
	found := store.find(ctx, id)!
	if !found.found {
		return error(no_workflow_run(c.args[0]))
	}
	entries := store.entries(ctx, id)!
	if c.has_option('json') {
		c.line(jinja.marshal(workflow.new_run_info(found.run, entries).json())!)
		return 0
	}
	show_run(mut c, found.run)
	if entries.len > 0 {
		c.line('')
		show_entries(mut c, entries)
	}
	return 0
}

// show_run prints a run's fields, one per line.
fn show_run(mut c console.Console, run workflow.RunRecord) {
	c.line('Run       ' + run.id)
	c.line('Workflow  ' + job_label(run.workflow))
	c.line('Status    ' + run.status.str())
	c.line('Queue     ' + run.connection + ':' + run.queue)
	if run.purge && run.status.ended() {
		c.line('Input     <data deleted>')
	} else {
		c.line('Input     ' + run.input)
	}
	mut names := run.attributes.keys()
	names.sort()
	for name in names {
		c.line('Attribute ' + name + '=' + run.attributes[name])
	}
	c.line('Started   ' + local_time(run.created_at))
	if !workflow.is_zero(run.finished_at) {
		c.line('Finished  ' + local_time(run.finished_at))
	}
	if !workflow.is_zero(run.wake_at) && !run.status.ended() {
		c.line('Wakes     ' + local_time(run.wake_at))
	}
	if run.output != '' {
		c.line('Output    ' + run.output)
	}
	if run.error != '' {
		label := if run.status == .cancelled { 'Reason    ' } else { 'Error     ' }
		c.line(label + run.error)
	}
}

// show_entries prints a run's journal as a table.
fn show_entries(mut c console.Console, entries []workflow.Entry) {
	mut rows := [][]string{}
	for entry in entries {
		tries := if entry.kind == .step { entry.tries.str() } else { '' }
		took := if workflow.is_zero(entry.finished_at) {
			''
		} else {
			terminal.elapsed(entry.finished_at - entry.started_at)
		}
		rows << [entry.kind.str(), entry.name, entry.status.str(), tries, took, entry.error]
	}
	builtin_table(mut c, ['Kind', 'Name', 'Status', 'Tries', 'Took', 'Error'], rows)
}

fn workflow_retry(ctx context.Context, mut c console.Console) !int {
	if c.args.len == 0 {
		return error('missing required argument `ID`: the IDs of the failed runs')
	}
	mut workflows := workflow.from(ctx)
	mut store := workflows.store()
	mut failing := false
	for given in c.args {
		id := workflow.RunID(given)
		if !store.find(ctx, id)!.found {
			c.error(no_workflow_run(given))
			failing = true
			continue
		}
		if !workflows.retry(ctx, id)! {
			c.error("workflow run `${id}` hasn't failed, or its data was deleted")
			failing = true
			continue
		}
		c.success('Workflow run `${id}` retried.')
	}
	return if failing { 1 } else { 0 }
}

fn workflow_cancel(ctx context.Context, mut c console.Console) !int {
	selection := workflow_selection(c)!
	reason := c.option('reason', '')
	mut workflows := workflow.from(ctx)
	mut store := workflows.store()
	mut ids := []workflow.RunID{}
	if c.args.len > 0 && !selection.empty() {
		return error('give either the IDs of the runs to cancel or filters, not both')
	} else if c.args.len > 0 {
		for given in c.args {
			ids << workflow.RunID(given)
		}
	} else if selection.empty() {
		return error('give the IDs of the runs to cancel, or select them with `--status`, `--name`, or `--attribute`')
	} else if (selection.status or { workflow.Status.pending }).ended() {
		return error("a run that has completed, failed, or been cancelled can't be cancelled")
	} else {
		for run in store.list(ctx, selection.filter())! {
			if !run.status.ended() {
				ids << run.id
			}
		}
		if ids.len == 0 {
			c.info('No unfinished workflow runs found.')
			return 0
		}
		if !c.has_option('force') {
			question := if ids.len == 1 {
				'Cancel 1 workflow run?'
			} else {
				'Cancel ${ids.len} workflow runs?'
			}
			if !c.confirm(ctx, question, false)! {
				c.info('Command cancelled.')
				return 1
			}
		}
	}

	mut failing := false
	for id in ids {
		if workflow.cancel(ctx, id, reason)! {
			c.success('Workflow run `${id}` cancelled.')
			continue
		}
		failing = true
		if store.find(ctx, id)!.found {
			c.error('workflow run `${id}` has already ended')
		} else {
			c.error(no_workflow_run(id))
		}
	}
	return if failing { 1 } else { 0 }
}

fn workflow_recover(ctx context.Context, mut c console.Console) !int {
	mut workflows := workflow.from(ctx)
	woken := workflows.recover(ctx)!
	if woken == 0 {
		c.info('No overdue workflow runs found.')
	} else if woken == 1 {
		c.success('1 workflow run woken.')
	} else {
		c.success('${woken} workflow runs woken.')
	}
	return 0
}

fn workflow_prune(ctx context.Context, mut c console.Console) !int {
	hours_text := c.option('hours', '24')
	hours := hours_text.int()
	if hours.str() != hours_text {
		return error('invalid value "${hours_text}" for flag -hours: parse error')
	}
	mut store := workflow.from(ctx).store()
	deleted := store.prune(ctx, date.now(ctx).add(-time.Duration(hours) * time.hour))!
	if deleted == 0 {
		c.info('No finished workflow runs found.')
	} else if deleted == 1 {
		c.success('1 workflow run deleted.')
	} else {
		c.success('${deleted} workflow runs deleted.')
	}
	return 0
}
