module laravel

import context
import os
import regex
import time
import laravel.config
import laravel.console
import laravel.db
import laravel.factory
import laravel.log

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
			problems << 'seeders: two seeders are named `${s.name}`'
		}
		seen[s.name] = true
	}
	return problems
}

// database_settings turns the configuration into the connections to open:
// the one DATABASE_URL describes, named `default`, and any you added.
fn database_settings(cfg config.Database, drivers []db.Driver, root string, app_logger &log.Logger, listener db.Listener) db.Settings {
	// Statements are logged as the db package's, which LOG_LEVEL can give a
	// level of its own ("info,db=debug").
	logger := if app_logger == unsafe { nil } { app_logger } else { app_logger.in_package('laravel/db') }
	mut connections := map[string]db.Connection{}
	if cfg.url != '' {
		connections['default'] = db.Connection{
			url:             cfg.url
			max_connections: cfg.max_connections
			init:            cfg.init
			time_precision:  cfg.time_precision
			max_lifetime:    cfg.max_lifetime
			logger:          logger
			listener:        listener
			write_url:       cfg.write_url
			read_hosts:      cfg.read_hosts
			sticky:          if cfg.sticky { db.Sticky.after_writes } else { db.Sticky.never }
		}
	}
	// A connection without a URL, as when its variable isn't set on this
	// machine, stays in the list: a query on it says what is missing.
	for name, conn in cfg.connections {
		connections[name] = db.Connection{
			url:             conn.url
			max_connections: conn.max_connections
			init:            conn.init
			time_precision:  conn.time_precision
			max_lifetime:    conn.max_lifetime
			logger:          logger
			listener:        listener
			write_url:       conn.write_url
			read_hosts:      conn.read_hosts
			sticky:          if conn.sticky { db.Sticky.after_writes } else { db.Sticky.never }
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

// Target is the database a command runs on: the default database, or the
// connection that --database names.
struct Target {
	ctx context.Context
	// url is where a missing database is created.
	url string
	// connection is the connection's name: the one --database gives, the
	// configured default, or default.
	connection string
}

// target returns the connection called name, or the default database when
// name is empty. A name that isn't a connection is an error, since it
// comes from the command line.
fn (a &Application) target(ctx context.Context, name string) !Target {
	database := a.app.config.database
	if name == '' {
		if database.default != '' {
			return Target{ctx, database.connections[database.default].url, database.default}
		}
		return Target{ctx, database.url, 'default'}
	}
	connection := database.connections[name] or {
		mut names := database.connections.keys()
		names.sort()
		if names.len == 0 {
			return error('database connection `${name}` isn\'t defined; add it to cfg.database.connections')
		}
		return error('database connection `${name}` isn\'t defined; the connections are `${names.join('`, `')}`')
	}
	return Target{db.connection(ctx, name), connection.url, name}
}

// confirm_in_production asks before a command changes a production
// database, unless it was given --force.
fn (a &Application) confirm_in_production(mut c console.Console) bool {
	if c.flag_bool('force') || a.app.config.app.env != config.production {
		return true
	}
	c.warn('The application is in production.')
	if !(c.confirm(context.background(), 'Are you sure you want to run this command?', false) or { false }) {
		c.info('Command cancelled.')
		return false
	}
	return true
}

// create_missing_database offers to create the target's database when its
// server doesn't have it, as on a new machine. --force creates it without
// asking. It returns false when the command should stop.
fn (a &Application) create_missing_database(mut c console.Console, target Target) !bool {
	db.exec(target.ctx, 'select 1') or {
		if db.failure_of(err) != .missing_database {
			// migrate reports any other failure when it connects.
			return true
		}
		name := db.database_name(target.url)
		if !c.flag_bool('force') {
			if !c.interactive() {
				return error('database `${name}` doesn\'t exist on connection `${target.connection}`; use `--force` to create it')
			}
			c.warn('Database `${name}` doesn\'t exist on connection `${target.connection}`.')
			if !(c.confirm(context.background(), 'Would you like to create it?', true) or { false }) {
				c.info('Command cancelled.')
				return false
			}
		}
		db.create_database(target.url, a.drivers)!
		c.success('Database `${name}` created.')
		return true
	}
	return true
}

// migrate runs the pending migrations on the default database, after
// loading its schema dump when it has run none, and returns how many it
// ran.
pub fn (a &Application) migrate(ctx context.Context) !int {
	return db.Migrator{
		migrations: a.migrations
		schema:     a.default_schema()
	}.migrate(ctx)
}

// fresh drops every table of the default database, loads its schema dump
// and runs every migration that the dump doesn't hold, as migrate:fresh
// does. It returns how many migrations it ran.
pub fn (a &Application) fresh(ctx context.Context) !int {
	return db.Migrator{
		migrations: a.migrations
		schema:     a.default_schema()
	}.fresh(ctx)
}

// default_schema returns the schema dump that migrate loads into the
// default database, or none when it has none.
pub fn (a &Application) default_schema() ?db.SchemaDump {
	target := a.target(a.base, '') or { return none }
	return a.schema_dump(target, '')
}

// SeedRun is one run of the seeders, which runs each seeder at most once.
@[heap]
struct SeedRun {
mut:
	app  &Application = unsafe { nil }
	done fn (name string, took time.Duration, failed ?IError) = unsafe { nil }
	ran  map[string]bool
}

const seed_run_key = 'laravel.seed_run'

fn (mut s SeedRun) call(ctx context.Context, seeder Seeder) ! {
	if s.ran[seeder.name] {
		return
	}
	s.ran[seeder.name] = true
	started := time.now()
	seeder.run(ctx) or {
		if s.done != unsafe { nil } {
			s.done(seeder.name, time.since(started), err)
		}
		return err
	}
	if s.done != unsafe { nil } {
		s.done(seeder.name, time.since(started), none)
	}
}

fn (a &Application) seeding(ctx context.Context, done fn (name string, took time.Duration, failed ?IError)) (context.Context, &SeedRun) {
	current := &SeedRun{
		app:  unsafe { a }
		done: done
	}
	// The run's factories share one faker, unless ctx has one, such as a
	// test's.
	faked := factory.with_faker(ctx, factory.faker_of(ctx))
	return context.with_value(faked, seed_run_key, context.Any(current)), current
}

// seeder returns the seeder with a name, or an error that lists the
// seeders there are.
fn (a &Application) seeder(name string) ![]Seeder {
	for seeder in a.seeders {
		if seeder.name == name {
			return [seeder]
		}
	}
	if a.seeders.len == 0 {
		return error('seeder `${name}` isn\'t defined; add it to the seeders in your options')
	}
	return error('seeder `${name}` isn\'t defined; the seeders are `${a.seeders.map(it.name).join('`, `')}`')
}

// seed runs the seeders you name, or every seeder when you name none, on
// the context's database. A seeder that another has already called in
// this run doesn't run again.
pub fn (a &Application) seed(ctx context.Context, names ...string) ! {
	mut seeders := a.seeders.clone()
	if names.len > 0 {
		seeders = []Seeder{}
		for name in names {
			seeders << a.seeder(name)!
		}
	}
	seeding, mut current := a.seeding(ctx, unsafe { nil })
	for seeder in seeders {
		current.call(seeding, seeder) or { return error('seeding `${seeder.name}`: ${err.msg()}') }
	}
}

// call_seeder runs another seeder from inside a seeder, with the context
// the seeder received. A seeder runs at most once in a run, so several
// seeders may call the one they all depend on.
pub fn call_seeder(ctx context.Context, name string) ! {
	mut current := seed_run_from(ctx) or {
		return error("laravel.call_seeder needs a seeding run's context: call it from a seeder, with the context that its run function received")
	}
	found := current.app.seeder(name)!
	current.call(ctx, found[0])!
}

fn seed_run_from(ctx context.Context) ?&SeedRun {
	v := ctx.value(seed_run_key) or { return none }
	if v is &SeedRun {
		return v
	}
	return none
}

// SeedReport collects what a seeding run printed about failures.
@[heap]
struct SeedReport {
mut:
	console  &console.Console = unsafe { nil }
	reported bool
}

// run_seeders runs seeders in one transaction, so a failure rolls back
// everything the run wrote, and prints each as it finishes.
fn (a &Application) run_seeders(ctx context.Context, mut c console.Console, seeders []Seeder) int {
	if seeders.len == 0 {
		c.info('No seeders found.')
		return 0
	}
	mut report := &SeedReport{
		console: unsafe { c }
	}
	seeding, mut current := a.seeding(ctx, fn [mut report] (name string, took time.Duration, failed ?IError) {
		if problem := failed {
			if !report.reported {
				report.reported = true
				report.console.error('${name} failed  ${took}\n${problem.msg()}')
			} else {
				report.console.error('${name} failed  ${took}')
			}
		} else {
			report.console.success('${name}  ${took}')
		}
	})
	db.transaction(seeding, fn [seeders, mut current] (tx context.Context) ! {
		for seeder in seeders {
			current.call(tx, seeder)!
		}
	}) or {
		if !report.reported {
			c.error(err.msg())
		}
		return 1
	}
	c.success('Database seeded.')
	return 0
}

fn plural(count int, word string) string {
	return if count == 1 { word } else { word + 's' }
}

fn (mut a Application) database_command(name string, base context.Context, mut c console.Console) int {
	return a.database_command_run(name, base, mut c) or {
		c.error(err.msg())
		return 1
	}
}

const empty_migration_list = 'pub const all = []db.Migration{}'

// schema_dir is where schema:dump writes a connection's dump, and where
// migrate looks for it.
const schema_dir = 'database/schema'

// base_path resolves a path from the command line against the
// application's directory.
fn (a &Application) base_path(path string) string {
	return if os.is_abs_path(path) { path } else { os.join_path(a.app.config.app.base_path, path) }
}

// schema_dump returns the dump that migrate loads into a database that
// has run no migrations: the file at path, which --schema-path gives, or
// else the connection's dump in the binary, which the options' schema
// holds, or else its dump in database/schema. A .dump file (a PostgreSQL
// archive) comes before a .sql one. It returns none when there is no such
// dump: migrate runs the migrations then.
fn (a &Application) schema_dump(target Target, path string) ?db.SchemaDump {
	if path != '' {
		contents := os.read_file(a.base_path(path)) or { return none }
		return db.SchemaDump{
			path:     path
			contents: contents
		}
	}
	files := ['${target.connection}-schema.dump', '${target.connection}-schema.sql']
	for file in files {
		if contents := a.schema[file] {
			return db.SchemaDump{
				path:     '${schema_dir}/${file}'
				contents: contents
			}
		}
	}
	for file in files {
		contents := os.read_file(os.join_path(a.app.config.app.base_path, schema_dir, file)) or { continue }
		return db.SchemaDump{
			path:     '${schema_dir}/${file}'
			contents: contents
		}
	}
	return none
}

// embedded_dumps is database/schema/schema.v as schema:dump writes it,
// listing the dumps in that directory, by file name.
fn embedded_dumps(files []string) string {
	list := if files.len == 0 {
		'map[string]string{}'
	} else {
		'{\n' + files.map("\t'${it}': \$embed_file('${it}').to_string()\n").join('') + '}'
	}
	return '// Module schema embeds the schema dumps that schema:dump writes, such as
// default-schema.sql, so migrate can build a new database from the binary
// after schema:dump --prune deletes the migrations. schema:dump rewrites
// this file to list every dump in this directory.
module schema

// dumps holds the application\'s schema dumps, by file name.
pub const dumps = ${list}
'
}

// embed_dumps rewrites database/schema/schema.v, when the application has
// one, to embed every dump in database/schema, so the next build of the
// binary carries the dump that schema:dump just wrote.
fn (a &Application) embed_dumps() ! {
	dir := os.join_path(a.app.config.app.base_path, schema_dir)
	list := os.join_path(dir, 'schema.v')
	if !os.exists(list) {
		return
	}
	mut files := (os.ls(dir) or { []string{} }).filter((it.ends_with('-schema.sql')
		|| it.ends_with('-schema.dump')) && os.is_file(os.join_path(dir, it)))
	files.sort()
	os.write_file(list, embedded_dumps(files))!
}

// prune_migrations deletes every migration file, and empties the list in
// migrations.v so the module still builds. It returns how many it deleted.
fn (a &Application) prune_migrations() !int {
	dir := os.join_path(a.app.config.app.base_path, 'database', 'migrations')
	list := os.join_path(dir, 'migrations.v')
	mut emptied := ''
	if os.exists(list) {
		content := os.read_file(list)!
		if !content.contains(empty_migration_list) {
			start := content.index('pub const all = [') or {
				return error('`database/migrations/migrations.v` has no `all` list to empty')
			}
			close := content.index_after_('\n]', start)
			if close < 0 {
				return error('`database/migrations/migrations.v` has an `all` list without a closing bracket on a line of its own')
			}
			emptied = content[..start] + empty_migration_list + content[close + 2..]
		}
	}
	entries := os.ls(dir) or { return 0 }
	mut pruned := 0
	for name in entries {
		if !name.ends_with('.v') || name == 'migrations.v' || name.ends_with('_test.v')
			|| os.is_dir(os.join_path(dir, name)) {
			continue
		}
		os.rm(os.join_path(dir, name))!
		pruned++
	}
	if emptied != '' {
		os.write_file(list, emptied)!
	}
	return pruned
}

// MigrationProgress prints each migration as it starts.
@[heap]
struct MigrationProgress {
mut:
	console &console.Console = unsafe { nil }
}

fn (mut a Application) database_command_run(name string, base context.Context, mut c console.Console) !int {
	if name == 'make:migration' {
		if c.args.len == 0 {
			return error('argument `NAME` is required: make:migration create_posts_table')
		}
		if c.has_option('create') && c.has_option('table') {
			return error("argument `--create` can't be used with `--table`")
		}
		path := make_migration(a.app.config.app.base_path, c.args[0], c.option('create', ''), c.option('table',
			''), time.utc())!
		c.success('Migration created at `${path}`.')
		return 0
	}
	target := a.target(base, c.option('database', ''))!
	match name {
		'migrate', 'migrate:fresh' {
			mut seed := c.flag_bool('seed')
			mut seeders := a.seeders.clone()
			if c.has_option('seeder') {
				// Check the name before migrating, so a typo doesn't leave
				// the database migrated but unseeded.
				seeders = a.seeder(c.option('seeder', ''))!
				seed = true
			}
			if !a.confirm_in_production(mut c) {
				return 1
			}
			if !a.create_missing_database(mut c, target)! {
				return 1
			}
			mut progress := &MigrationProgress{
				console: unsafe { c }
			}
			mut migrator := db.Migrator{
				migrations: a.migrations
				starting:   fn [mut progress] (migration string) {
					progress.console.step('Migrating `${migration}`...')
				}
				schema:     a.schema_dump(target, c.option('schema-path', ''))
				loading:    fn [mut progress] (path string) {
					progress.console.step('Loading schema dump `${path}`...')
				}
			}
			// --schema-only loads the dump without running any migrations.
			if c.flag_bool('schema-only') {
				migrator = db.Migrator{
					...migrator
					migrations: []
				}
			}
			mut ran := 0
			if name == 'migrate:fresh' {
				c.step('Dropping all tables...')
				ran = migrator.fresh(target.ctx)!
			} else {
				ran = migrator.migrate(target.ctx)!
			}
			if c.flag_bool('schema-only') {
			} else if ran == 0 {
				c.info('No pending migrations found.')
			} else {
				c.success('${ran} ${plural(ran, 'migration')} ran.')
			}
			if seed {
				return a.run_seeders(target.ctx, mut c, seeders)
			}
		}
		'migrate:status' {
			a.migration_status(mut c, target)!
		}
		'schema:dump' {
			path := c.option('path', '${schema_dir}/${target.connection}-schema.sql')
			os.mkdir_all(os.dir(a.base_path(path)))!
			db.dump_schema(target.ctx, a.base_path(path), c.flag_bool('without-migration-data'))!
			a.embed_dumps()!
			c.success('Database schema dumped to `${path}`.')
			if c.flag_bool('prune') {
				pruned := a.prune_migrations()!
				c.success('${pruned} ${plural(pruned, 'migration')} pruned.')
			}
		}
		'db:seed' {
			mut seeders := a.seeders.clone()
			if c.args.len > 0 {
				seeders = a.seeder(c.args[0])!
			}
			if !a.confirm_in_production(mut c) {
				return 1
			}
			return a.run_seeders(target.ctx, mut c, seeders)
		}
		'db:wipe' {
			if !a.confirm_in_production(mut c) {
				return 1
			}
			db.drop_all_tables(target.ctx)!
			c.success('Dropped all tables.')
		}
		else {}
	}
	return 0
}

// migration_status lists each migration and whether it has run, then
// warns about migration files that the application doesn't list.
fn (a &Application) migration_status(mut c console.Console, target Target) ! {
	statuses := db.Migrator{
		migrations: a.migrations
	}.status(target.ctx) or {
		if db.failure_of(err) == .missing_database {
			return error('database `${db.database_name(target.url)}` doesn\'t exist on connection `${target.connection}`; run `migrate` to create it')
		}
		return err
	}
	mut listed := statuses.clone()
	mut squashed := 0
	if _ := a.schema_dump(target, '') {
		// The dump records the migrations that it squashes, whose files
		// schema:dump --prune deleted.
		listed = statuses.filter(!(it.batch > 0 && !it.registered))
		squashed = statuses.len - listed.len
	}
	mut latest := ''
	for status in listed {
		if status.batch > 0 && status.name > latest {
			latest = status.name
		}
	}
	mut rows := [][]string{}
	for status in listed {
		label := if status.batch > 0 && !status.registered {
			'ran, not registered'
		} else if status.batch > 0 {
			'ran'
		} else if status.name < latest {
			'pending, out of order'
		} else {
			'pending'
		}
		rows << [status.name, if status.batch > 0 { status.batch.str() } else { '' }, label]
	}
	if rows.len > 0 {
		builtin_table(mut c, ['Migration', 'Batch', 'Status'], rows)
	}
	if squashed == 1 {
		c.info('1 migration is squashed into the schema dump.')
	} else if squashed > 1 {
		c.info('${squashed} migrations are squashed into the schema dump.')
	} else if rows.len == 0 {
		c.info('No migrations found.')
	}
	for name in a.unlisted_migrations() {
		c.warn("The migration in `database/migrations/${name}.v` isn't in `all`, so `migrate` doesn't run it.")
	}
}

// migration_file matches the name of a file that make:migration writes.
fn is_migration_file(name string) bool {
	mut re := regex.regex_opt(r'^\d{4}_\d{2}_\d{2}_\d{6}_\w+\.v$') or { return false }
	return re.matches_string(name) && !name.ends_with('_test.v')
}

// unlisted_migrations returns the migrations in the application's
// migrations directory that it doesn't list. A server that has only the
// binary has no directory, and so none.
fn (a &Application) unlisted_migrations() []string {
	mut entries := os.ls(os.join_path(a.app.config.app.base_path, 'database', 'migrations')) or { return []string{} }
	entries.sort()
	mut unlisted := []string{}
	for entry in entries {
		name := entry.trim_string_right('.v')
		if is_migration_file(entry) && !a.migrations.any(it.name == name) {
			unlisted << name
		}
	}
	return unlisted
}

// guess_table reads the table a migration's name is about: create_posts_table
// creates posts, and add_slug_to_posts_table changes posts.
fn guess_table(name string) (string, bool) {
	trimmed := name.trim_string_right('_table')
	if trimmed.starts_with('create_') && trimmed.len > 7 {
		return trimmed[7..], true
	}
	for word in ['_to_', '_from_', '_in_'] {
		if at := trimmed.last_index(word) {
			if at > 0 && at + word.len < trimmed.len {
				return trimmed[at + word.len..], false
			}
		}
	}
	return '', false
}

// Words that can't name a V function, and so can't name a migration.
const reserved_words = ['as', 'asm', 'assert', 'atomic', 'break', 'const', 'continue', 'defer',
	'else', 'enum', 'false', 'fn', 'for', 'go', 'goto', 'if', 'implements', 'import', 'in',
	'interface', 'is', 'isreftype', 'lock', 'match', 'module', 'mut', 'none', 'or', 'pub', 'return',
	'rlock', 'select', 'shared', 'sizeof', 'spawn', 'static', 'struct', 'true', 'type', 'typeof',
	'union', 'unsafe', 'volatile', 'main', 'init']

// make_migration writes a new migration file in database/migrations, whose
// name starts with the time so migrations run in the order you make them,
// and adds it to the `all` list in migrations.v. It returns the file's
// path from the application's directory.
fn make_migration(root string, given string, create string, change string, now time.Time) !string {
	name := given.to_lower().replace(' ', '_').replace('-', '_')
	if name == '' || !name.bytes().all(it.is_letter() || it.is_digit() || it == `_`)
		|| !name[0].is_letter() || name in reserved_words {
		return error('migration name `${given}` needs to start with a letter and have only letters, digits, and underscores')
	}
	if name.ends_with('_test') {
		return error("migration name `${name}` can't end in `_test`, since V builds a file whose name ends in `_test.v` only for tests")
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
	existing := os.ls(dir) or { []string{} }
	for file in existing {
		if file.ends_with('_${name}.v') {
			return error('a migration named `${name}` already exists in `database/migrations/${file}`')
		}
	}
	// Two migrations made in the same second would share a prefix and run
	// in alphabetical order, so each new one takes a later second.
	mut at := now
	mut stamp := at.custom_format('YYYY_MM_DD_HHmmss')
	for existing.any(it >= stamp && it != 'migrations.v') {
		at = at.add_seconds(1)
		stamp = at.custom_format('YYYY_MM_DD_HHmmss')
	}
	migration := '${stamp}_${name}'
	body := if table == '' {
		'\t// Change your schema here with the schema builder or db.exec.\n\t_ := ctx\n'
	} else if creating {
		"\tschema.create(ctx, '${table}', fn (mut table schema.Blueprint) {\n\t\ttable.id()\n\t\ttable.timestamps()\n\t})!\n"
	} else {
		"\tschema.alter(ctx, '${table}', fn (mut table schema.Blueprint) {\n\t})!\n"
	}
	imports := if table == '' { 'import context\n' } else { 'import context\nimport laravel.schema\n' }
	source := 'module migrations\n\n${imports}\nfn ${name}(ctx context.Context) ! {\n${body}}\n'

	// The list is worked out before anything is written, so a list that
	// can't be changed leaves no migration file behind.
	list := os.join_path(dir, 'migrations.v')
	entry := "\tdb.Migration{\n\t\tname: '${migration}'\n\t\trun:  ${name}\n\t},\n"
	mut listed := "// Module migrations holds the application's database migrations.\n// make:migration writes each one and adds it to all.\nmodule migrations\n\nimport laravel.db\n\n// all are the application's migrations, which migrate runs in name order.\npub const all = [\n${entry}]\n"
	if os.exists(list) {
		mut content := os.read_file(list)!
		// schema:dump --prune leaves the list empty, on one line.
		content = content.replace(empty_migration_list, 'pub const all = [\n]')
		start := content.index('pub const all = [') or {
			return error('`database/migrations/migrations.v` has no `all` list to add to')
		}
		close := content.index_after_('\n]', start)
		if close < 0 {
			// An empty list is written on one line: pub const all = []db.Migration{}
			return error('`database/migrations/migrations.v` has an `all` list without a closing bracket on a line of its own; write it as `pub const all = [` and `]` on separate lines')
		}
		listed = content[..close + 1] + entry + content[close + 1..]
	}
	os.mkdir_all(dir)!
	os.write_file(os.join_path(dir, '${migration}.v'), source)!
	os.write_file(list, listed)!
	return 'database/migrations/${migration}.v'
}
