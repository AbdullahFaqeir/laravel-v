module laravel

import laravel.console
import laravel.workflow

// The arguments and options of Laravel's commands, with the Go port's
// help texts.

fn (b Builtin) arguments() []console.Argument {
	return match b.name {
		'help' {
			[console.Argument{
				name:        'COMMAND'
				description: 'The command to describe; omit it to list all commands'
			}]
		}
		'cache:clear' {
			[console.Argument{
				name:        'STORE'
				description: 'The cache store to clear; omit it to clear the CACHE_STORE store'
			}]
		}
		'cache:prune' {
			[console.Argument{
				name:        'STORE'
				description: 'The cache store to prune; omit it to prune the CACHE_STORE store'
			}]
		}
		'db:seed' {
			[console.Argument{
				name:        'SEEDER'
				description: 'The seeder to run; omit it to run every seeder'
			}]
		}
		'make:migration' {
			[console.Argument{
				name:        'NAME'
				description: "The migration's name: create_posts_table creates posts, and add_slug_to_posts_table changes it"
				required:    true
			}]
		}
		'make:command' {
			[console.Argument{
				name:        'NAME'
				description: "The command's type, such as PrunePosts, or its name, such as posts:prune"
				required:    true
			}]
		}
		'make:job' {
			[console.Argument{
				name:        'NAME'
				description: "The job's type, such as ProcessPodcast, or orders.Fulfill for a job in the orders module"
				required:    true
			}]
		}
		'vendor:publish' {
			[
				console.Argument{
					name:        'NAMESPACE'
					description: "The views' namespace, such as mail, copied into resources/views/vendor"
					required:    true
				},
				console.Argument{
					name:        'VIEW'
					description: 'The views to copy, such as button; omit them to copy every view'
					many:        true
				},
			]
		}
		'feature:purge' {
			[console.Argument{
				name:        'FEATURES'
				description: 'The features to purge; omit them to purge every stored feature'
				many:        true
			}]
		}
		'search:import' {
			[console.Argument{
				name:        'MODEL'
				description: 'The searchable model to import, such as Post or models.Post'
				required:    true
			}]
		}
		'search:flush' {
			[console.Argument{
				name:        'MODEL'
				description: 'The searchable model whose index to flush, such as Post or models.Post'
				required:    true
			}]
		}
		'search:index' {
			[console.Argument{
				name:        'MODEL'
				description: "The searchable models whose indexes to sync, such as Post, or every searchable model's"
				many:        true
			}]
		}
		'search:delete-index' {
			[console.Argument{
				name:        'NAME'
				description: "The searchable model whose index to delete, such as Post, or the index's name, such as posts, which SEARCH_PREFIX goes in front of"
				required:    true
			}]
		}
		'queue:work' {
			[console.Argument{
				name:        'CONNECTION'
				description: 'The connection to work; omit it for the default connection'
			}]
		}
		'queue:clear' {
			[console.Argument{
				name:        'CONNECTION'
				description: 'The connection; omit it for the default connection'
			}]
		}
		'queue:pause', 'queue:continue' {
			[console.Argument{
				name:        'QUEUE'
				description: 'The queue, as connection:queue, or a queue on the default connection'
			}]
		}
		'queue:retry' {
			[console.Argument{
				name:        'ID'
				description: 'The IDs of the failed jobs, all, or a Laravel Cloud URL for failed jobs it kept'
				required:    true
				many:        true
			}]
		}
		'queue:forget' {
			[console.Argument{
				name:        'ID'
				description: 'The ID of the failed job'
				required:    true
			}]
		}
		'queue:retry-batch' {
			[console.Argument{
				name:        'ID'
				description: 'The IDs of the batches'
				required:    true
				many:        true
			}]
		}
		'workflow:show' {
			[console.Argument{
				name:        'ID'
				description: "The run's ID"
				required:    true
			}]
		}
		'workflow:retry' {
			[console.Argument{
				name:        'ID'
				description: 'The IDs of the failed runs'
				required:    true
				many:        true
			}]
		}
		'workflow:cancel' {
			[console.Argument{
				name:        'ID'
				description: 'The IDs of the runs; omit them to cancel the unfinished runs the filters select'
				many:        true
			}]
		}
		else {
			[]console.Argument{}
		}
	}
}

fn (b Builtin) flags(mut f console.Flags) {
	match b.name {
		'serve' {
			f.string_var('host', '', "Listen on this `address`, instead of the server configuration's")
			port_flag(mut f, "Listen on this `port`, instead of the server configuration's")
		}
		'route:list' {
			f.bool_var('json', false, 'Print the routes as JSON')
			f.string_var('path', '', 'Only include URIs containing this `text`')
			f.string_var('name', '', 'Only include names containing this `text`')
			f.string_var('handler', '', 'Only include handlers containing this `text`')
			f.string_var('method', '', 'Only include routes that answer this `method`')
			f.bool_var('middleware', false, "Show each route's middleware under its handler, as -v does")
		}
		'key:generate' {
			f.bool_var('show', false, 'Print the key without changing .env')
			f.bool_var('force', false, 'Replace an existing key, making previously encrypted data unreadable')
		}
		'migrate', 'migrate:fresh' {
			f.bool_var('force', false, 'Run without asking in production, and create a missing database')
			f.string_var('database', '', 'Migrate the connection with this `name`, instead of the default database')
			f.bool_var('seed', false, 'Run the seeders after migrating')
			f.string_var('seeder', '', 'Run the seeder with this `name` after migrating')
			f.string_var('schema-path', '', "Load the schema dump at this `path`, instead of the connection's")
			f.bool_var('schema-only', false, 'Load the schema dump without running any migrations')
		}
		'migrate:status' {
			f.string_var('database', '', 'Read the connection with this `name`, instead of the default database')
		}
		'schema:dump' {
			f.string_var('database', '', 'Dump the connection with this `name`, instead of the default database')
			f.string_var('path', '', 'Write the dump to this `path`, instead of database/schema/<connection>-schema.sql')
			f.bool_var('prune', false, 'Delete every migration file after dumping')
			f.bool_var('without-migration-data', false, 'Leave out the rows of the migrations table')
		}
		'db:seed' {
			f.bool_var('force', false, 'Run without asking in production')
			f.string_var('database', '', 'Seed the connection with this `name`, instead of the default database')
		}
		'db:wipe' {
			f.bool_var('force', false, 'Run without asking in production')
			f.string_var('database', '', 'Wipe the connection with this `name`, instead of the default database')
		}
		'make:migration' {
			f.string_var('create', '', 'The `table` the migration creates')
			f.string_var('table', '', 'The `table` the migration changes')
		}
		'feature:purge' {
			f.func_var('except', 'Keep this `feature`; pass it once for each', fn (_ string) ! {})
			f.bool_var('except-defined', false, 'Keep every feature the application still defines')
		}
		'reverb:start' {
			f.string_var('host', '', "Listen on this `address`, instead of the Reverb configuration's")
			port_flag(mut f, "Listen on this `port`, instead of the Reverb configuration's")
			f.func_var('path', "Prefix every route with this `path`, instead of the Reverb configuration's",
				fn (_ string) ! {})
			f.bool_var('debug', false, 'Show each connection, subscription, and message')
		}
		'search:import' {
			f.bool_var('fresh', false, 'Remove every document from the index before importing')
		}
		'queue:work' {
			f.string_var('queue', '', 'The `queues` to work, in priority order, such as high,default')
			f.int_var('concurrency', 1, 'The `count` of jobs to run at the same time')
			f.int_var('sleep', 3, 'How many `seconds` to wait before checking again when no job is available')
			f.int_var('max-jobs', 0, 'Stop after taking this `count` of jobs, once they finish')
			f.int_var('max-time', 0, 'Stop after this many `seconds`, once running jobs finish')
			f.bool_var('stop-when-empty', false, 'Stop once the queues are empty')
		}
		'queue:clear' {
			f.string_var('queue', '', "The `queue` to clear; omit it for the connection's queue")
		}
		'queue:pause' {
			f.bool_var('all', false, 'Pause every queue on every connection')
		}
		'queue:continue' {
			f.bool_var('all', false, 'Continue every queue that queue:pause --all paused')
		}
		'queue:flush' {
			f.int_var('hours', 0, 'Only delete the jobs that failed more than this many `hours` ago')
		}
		'queue:prune-batches' {
			f.int_var('hours', 24, 'Delete the batches that finished more than this many `hours` ago')
			f.int_var('unfinished', 0, 'Also delete unfinished batches created more than this many `hours` ago')
			f.int_var('cancelled', 0, 'Also delete cancelled batches created more than this many `hours` ago')
		}
		'schedule:list' {
			f.bool_var('json', false, 'Print the tasks as JSON')
		}
		'workflow:list' {
			workflow_selection_flags(mut f)
			f.bool_var('json', false, 'Print the runs as JSON')
		}
		'workflow:show' {
			f.bool_var('json', false, 'Print the run as JSON')
		}
		'workflow:cancel' {
			workflow_selection_flags(mut f)
			f.string_var('reason', '', "The `reason` the runs are cancelled, which workflow:show shows")
			f.bool_var('force', false, 'Cancel the runs a filter selects without asking')
		}
		'workflow:prune' {
			f.int_var('hours', 24, 'Delete runs that finished more than this many `hours` ago')
		}
		'down' {
			f.string_var('redirect', '', 'The `path` that every request is redirected to')
			f.string_var('render', '', 'The `view` to render in place of the error page')
			f.int_var('retry', 0, 'The `seconds` to send in the Retry-After header')
			f.int_var('refresh', 0, 'The `seconds` after which the browser reloads the page')
			f.string_var('secret', '', 'The `secret` path that lets a visitor bypass maintenance mode')
			f.bool_var('with-secret', false, 'Generate a secret that lets a visitor bypass maintenance mode')
			f.int_var('status', 503, 'The `status` code to answer with')
		}
		else {}
	}
}

// port_flag declares a --port option, with usage as its help, that takes
// a port number.
fn port_flag(mut f console.Flags, usage string) {
	f.func_var('port', usage, fn (value string) ! {
		digits := value.trim_left('+-')
		if digits == '' || !digits.bytes().all(it.is_digit()) {
			return error('expected a whole number')
		}
		if value.starts_with('-') || digits.len > 5 || value.int() > 65535 {
			return error('expected a number from 0 to 65535')
		}
	})
}

// workflow_selection_flags declares the options that select workflow runs.
fn workflow_selection_flags(mut f console.Flags) {
	f.func_var('status', 'Only runs with this `status`: pending, running, waiting, completed, failed, or cancelled',
		fn (value string) ! {
		workflow.parse_status(value) or {
			return error('expected pending, running, waiting, completed, failed, or cancelled')
		}
	})
	f.string_var('name', '', 'Only runs of the workflow with this registered `name`')
	f.func_var('attribute', 'Only runs with this attribute, as `name=value`; repeat it to require several',
		fn (value string) ! {
		if !value.contains('=') {
			return error('expected `name=value`')
		}
	})
	f.int_var('limit', 50, 'Select at most this `count` of runs')
}
