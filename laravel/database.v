module laravel

import context
import os
import time
import laravel.config
import laravel.console
import laravel.db
import laravel.schema

// Seeder fills the database with starting or test data. db:seed runs every
// seeder in your list, in order, in one transaction.
pub struct Seeder {
pub:
	name string
	run  fn (ctx context.Context) ! = unsafe { nil }
}

fn check_seeders(seeders []Seeder) []string {
	mut problems := []string{}
	mut seen := map[string]bool{}
	for s in seeders {
		if s.name == '' || s.run == unsafe { nil } {
			problems << 'seeders: every seeder needs a name and a run function'
			continue
		}
		if s.name in seen {
			problems << 'seeders: ${s.name} is listed twice'
		}
		seen[s.name] = true
	}
	return problems
}

// database_settings turns the configuration into the connections to open:
// the one DATABASE_URL describes, named `default`, and any you added.
fn database_settings(cfg config.Database, drivers []db.Driver, root string) db.Settings {
	mut connections := map[string]db.Connection{}
	if cfg.url != '' {
		connections['default'] = db.Connection{
			url:             cfg.url
			max_connections: cfg.max_connections
		}
	}
	for name, conn in cfg.connections {
		if conn.url != '' {
			connections[name] = db.Connection{
				url:             conn.url
				max_connections: conn.max_connections
			}
		}
	}
	default := if cfg.default != '' { cfg.default } else { 'default' }
	if cfg.default == '' && connections.len == 0 {
		return db.Settings{
			drivers:   drivers
			base_path: root
		}
	}
	return db.Settings{
		drivers:     drivers
		default:     default
		connections: connections
		base_path:   root
	}
}

// Progress collects what a command reports as it runs.
@[heap]
struct Progress {
mut:
	lines []string
}

fn (mut a Application) scoped(ctx context.Context, c &console.Console) context.Context {
	name := c.option('database', '')
	return if name != '' { db.connection(ctx, name) } else { ctx }
}

// confirm_production asks before a command changes a production database.
// --force runs without asking; without a terminal the command stops.
fn (a &Application) confirm_production(mut c console.Console) bool {
	if a.app.config.app.env != config.production || c.has_option('force') {
		return true
	}
	if c.confirm('The application is in production. Run this command?') {
		return true
	}
	c.error('Command cancelled: the application is in production. Pass --force to run it without asking.')
	return false
}

// migrate runs the pending migrations and returns what it ran.
pub fn (a &Application) migrate(ctx context.Context) ![]string {
	mut progress := &Progress{}
	db.migrate(ctx, a.migrations, fn [mut progress] (name string, took time.Duration) {
		progress.lines << '${name}  ${took}'
	})!
	return progress.lines
}

// seed runs the seeders, or only the one you name, in one transaction, so
// a failure rolls back everything the run wrote.
pub fn (a &Application) seed(ctx context.Context, only string) ![]string {
	seeders := if only == '' { a.seeders } else { a.seeders.filter(it.name == only) }
	if only != '' && seeders.len == 0 {
		return error('seeders: no seeder is named "${only}"')
	}
	mut progress := &Progress{}
	db.transaction(ctx, fn [seeders, mut progress] (tx context.Context) ! {
		for seeder in seeders {
			started := time.now()
			seeder.run(tx) or { return error('seeders: ${seeder.name} failed: ${err.msg()}') }
			progress.lines << '${seeder.name}  ${time.since(started)}'
		}
	})!
	return progress.lines
}

fn (mut a Application) database_command(name string, base context.Context, mut c console.Console) int {
	ctx := a.scoped(base, c)
	match name {
		'migrate', 'migrate:fresh' {
			if !a.confirm_production(mut c) {
				return 1
			}
			if name == 'migrate:fresh' {
				schema.drop_all_tables(ctx) or {
					c.error(err.msg())
					return 1
				}
				c.line('  Dropped all tables.')
			}
			ran := a.migrate(ctx) or {
				c.error(err.msg())
				return 1
			}
			for line in ran {
				c.line('  ${line}')
			}
			c.info(if ran.len == 0 { 'Nothing to migrate.' } else { 'Ran ${ran.len} ${if ran.len == 1 {
					'migration'
				} else {
					'migrations'
				}}.' })
			if c.has_option('seed') || c.has_option('seeder') {
				return a.seed_command(ctx, c.option('seeder', ''), mut c)
			}
		}
		'migrate:status' {
			states := db.migration_states(ctx, a.migrations) or {
				c.error(err.msg())
				return 1
			}
			c.table(['Migration', 'Batch', 'Status'], states.map([it.name, if it.batch > 0 {
				it.batch.str()
			} else {
				''
			}, it.status]))
		}
		'db:seed' {
			if !a.confirm_production(mut c) {
				return 1
			}
			return a.seed_command(ctx, if c.args.len > 0 { c.args[0] } else { '' }, mut c)
		}
		'db:wipe' {
			if !a.confirm_production(mut c) {
				return 1
			}
			schema.drop_all_tables(ctx) or {
				c.error(err.msg())
				return 1
			}
			c.info('Dropped all tables.')
		}
		'make:migration' {
			if c.args.len == 0 {
				c.error('Give the migration a name: make:migration create_posts_table')
				return 1
			}
			path := make_migration(a.app.root, c.args[0], c.option('create', ''), c.option('table',
				''), time.utc()) or {
				c.error(err.msg())
				return 1
			}
			c.info('Migration [${path}] created.')
		}
		else {}
	}
	return 0
}

fn (mut a Application) seed_command(ctx context.Context, only string, mut c console.Console) int {
	ran := a.seed(ctx, only) or {
		c.error(err.msg())
		return 1
	}
	for line in ran {
		c.line('  ${line}')
	}
	c.info('Database seeded.')
	return 0
}

// guess_table reads the table a migration's name is about: create_posts_table
// creates posts, and add_slug_to_posts_table changes posts.
fn guess_table(name string) (string, bool) {
	trimmed := name.trim_string_right('_table')
	if trimmed.starts_with('create_') {
		return trimmed[7..], true
	}
	for word in ['_to_', '_from_', '_in_'] {
		if at := trimmed.last_index(word) {
			return trimmed[at + word.len..], false
		}
	}
	return '', false
}

// make_migration writes a new migration file in database/migrations, whose
// name starts with the time so migrations run in the order you make them,
// and adds it to the `all` list in migrations.v.
fn make_migration(root string, given string, create string, change string, now time.Time) !string {
	name := given.to_lower().replace(' ', '_').replace('-', '_')
	if name == '' || !name.bytes().all(it.is_letter() || it.is_digit() || it == `_`) || name[0].is_digit() {
		return error('A migration\'s name has letters, digits and underscores, and starts with a letter: create_posts_table')
	}
	mut table, mut creating := guess_table(name)
	if create != '' {
		table = create
		creating = true
	} else if change != '' {
		table = change
		creating = false
	}
	dir := os.join_path(root, 'database', 'migrations')
	os.mkdir_all(dir)!
	existing := os.ls(dir) or { []string{} }
	if existing.any(it.ends_with('_${name}.v')) {
		return error('A migration named ${name} already exists.')
	}
	// Two migrations made in the same second would share a prefix and run
	// in alphabetical order, so each new one takes a later second.
	mut at := now
	mut stamp := at.custom_format('YYYY_MM_DD_HHmmss')
	for existing.any(it >= stamp && it != 'migrations.v') {
		at = at.add_seconds(1)
		stamp = at.custom_format('YYYY_MM_DD_HHmmss')
	}
	file := os.join_path(dir, '${stamp}_${name}.v')
	body := if table == '' {
		'\t// Change your schema here with the schema builder or db.exec.\n\t_ := ctx\n'
	} else if creating {
		"\tschema.create(ctx, '${table}', fn (mut table schema.Blueprint) {\n\t\ttable.id()\n\t\ttable.timestamps()\n\t})!\n"
	} else {
		"\tschema.alter(ctx, '${table}', fn (mut table schema.Blueprint) {\n\t\t// table.string('name')\n\t})!\n"
	}
	imports := if table == '' { 'import context\n' } else { 'import context\nimport laravel.schema\n' }
	os.write_file(file, 'module migrations\n\n${imports}\nfn ${name}(ctx context.Context) ! {\n${body}}\n')!

	list := os.join_path(dir, 'migrations.v')
	entry := "\tdb.Migration{\n\t\tname: '${stamp}_${name}'\n\t\trun:  ${name}\n\t},\n"
	if !os.exists(list) {
		os.write_file(list, 'module migrations\n\nimport laravel.db\n\n// all lists the migrations, which is how the application finds them.\npub const all = [\n${entry}]\n')!
		return file
	}
	content := os.read_file(list)!
	start := content.index('pub const all = [') or {
		return error('${list} has no `pub const all = [` list; add ${stamp}_${name} to your migrations yourself')
	}
	close := content.index_after_('\n]', start)
	if close < 0 {
		return error('${list}: the `all` list has no closing bracket on a line of its own')
	}
	os.write_file(list, content[..close + 1] + entry + content[close + 1..])!
	return file
}
