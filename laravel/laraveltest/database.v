module laraveltest

import context
import crypto.sha256
import os
import sync
import laravel
import laravel.config
import laravel.db

// The lock that a test program holds on its copy of the test database:
// "laratest" in ASCII.
const copy_lock = i64(0x6c61726174657374)
const max_copies = 64
const build_table = 'laraveltest_build'

// Build says which test program last built a copy of the test database.
struct Build {
	package       string
	binary_sha256 string
	seeders       string
}

// Copy is this test program's copy of the test database.
@[heap]
struct Copy {
mut:
	url string
	// holder keeps the copy locked for as long as the program runs.
	holder ?db.Conn
	// seeded describes the seeders that seeded the copy once.
	seeded string
}

// Shared is what the clients of one test program share.
@[heap]
struct Shared {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	copies   map[string]&Copy // by the URL that names the test database
	migrated map[string]bool  // the databases that tests named themselves
	clients  []&Client        // the clients on a server database, still open
}

const program = &Shared{}

// configured_database_url returns the DATABASE_URL the application under
// test would read: from the test's own env, the options' env, the
// program's environment, .env.testing or .env.
fn configured_database_url(opts laravel.Options, env map[string]string) string {
	root := if opts.root != '' { os.real_path(opts.root) } else { laravel.find_root() }
	mut read := config.read_testing_env(root)
	read.with(env)
	return read.string('DATABASE_URL', '')
}

// source_files lists the V files under a directory, its v.mod and its
// schema dumps, without the directories that hold no code.
fn source_files(dir string, mut found []string) {
	mut entries := os.ls(dir) or { return }
	entries.sort()
	for entry in entries {
		path := os.join_path(dir, entry)
		if os.is_dir(path) {
			if !entry.starts_with('.') && entry !in ['storage', 'node_modules', 'public', 'vendor'] {
				source_files(path, mut found)
			}
		} else if entry.ends_with('.v') || entry == 'v.mod' || entry.ends_with('-schema.sql')
			|| entry.ends_with('-schema.dump') {
			found << path
		}
	}
}

// this_build identifies the tests that are running: the test program's
// name, and a hash of the application's source and schema dumps, those on
// disk and those in the options, and of its migrations' names. V builds a
// different binary from the same source each time, so the source says
// whether the migrations a copy was built from may have changed; their
// names catch a change where the source is elsewhere, such as a package's
// migration.
fn this_build(root string, dumps map[string]string, migrations ...string) !Build {
	mut files := []string{}
	source_files(root, mut files)
	mut digest := sha256.new()
	for file in files {
		digest.write(file[root.len..].bytes())!
		digest.write([u8(0)])!
		digest.write(os.read_bytes(file)!)!
		digest.write([u8(0)])!
	}
	mut names := dumps.keys()
	names.sort()
	for name in names {
		digest.write('schema:${name}'.bytes())!
		digest.write([u8(0)])!
		digest.write(dumps[name].bytes())!
		digest.write([u8(0)])!
	}
	for name in migrations {
		digest.write('migration:${name}'.bytes())!
		digest.write([u8(0)])!
	}
	return Build{
		package:       os.file_name(os.executable())
		binary_sha256: digest.sum([]u8{}).hex()
	}
}

fn driver_for(url string, drivers []db.Driver) !db.Driver {
	scheme := url.all_before(':').to_lower()
	for driver in drivers {
		if scheme in driver.schemes {
			return driver
		}
	}
	return error('no driver handles ${scheme}:; add it to the drivers in your options')
}

// Held is the result of trying to lock a copy: a connection that holds the
// lock, or nothing when another test program has it.
struct Held {
mut:
	conn ?db.Conn
}

// hold connects to a copy and tries to lock it for this program.
fn hold(url string, driver db.Driver) !Held {
	scheme := url.all_before(':').to_lower()
	mut conn := driver.open(db.Options{
		url:    url
		scheme: scheme
	})!
	stmt := if driver.dialect(scheme) == .postgres {
		'select pg_try_advisory_lock(${copy_lock})'
	} else {
		"select get_lock(left(concat('laraveltest:', database()), 64), 0) = 1"
	}
	answer := conn.query(stmt, []db.Value{}) or {
		conn.close()
		return err
	}
	found := answer.rows
	claimed := found.len > 0 && found[0].values.len > 0 && match found[0].values[0] {
		bool { found[0].values[0] as bool }
		else { found[0].values[0].i64_or(0) == 1 }
	}
	if !claimed {
		conn.close()
		return Held{}
	}
	return Held{
		conn: conn
	}
}

// last_build reads which program built the copy a connection is on.
fn last_build(mut conn db.Conn, dialect db.Dialect) !Build {
	exists := conn.query(if dialect == .postgres {
		"select 1 from information_schema.tables where table_schema = current_schema() and table_name = '${build_table}'"
	} else {
		"select 1 from information_schema.tables where table_schema = database() and table_name = '${build_table}'"
	}, []db.Value{})!
	if exists.rows.len == 0 {
		return Build{}
	}
	builds := conn.query('select package, binary_sha256, seeders from ${build_table}', []db.Value{})!.rows
	if builds.len != 1 {
		return Build{}
	}
	return db.read[Build](builds[0], db.Source{})!
}

// Claim is a copy this program has locked, and whether its tables are
// those of this build of the tests.
struct Claim {
mut:
	url     string
	conn    ?db.Conn
	current bool
}

// claim locks a copy of the test database that no other test program
// holds: first one that this test file built before, so its tables may
// still be current, then any free one, creating a new copy if it must.
fn claim(base string, want Build, drivers []db.Driver) !Claim {
	driver := driver_for(base, drivers)!
	dialect := driver.dialect(base.all_before(':').to_lower())
	name := db.database_name(base)
	for n in 1 .. max_copies + 1 {
		url := db.with_database_name(base, '${name}_${n}')
		mut held := hold(url, driver) or {
			if db.failure_of(err) == .missing_database {
				break
			}
			return err
		}
		mut conn := held.conn or { continue }
		last := last_build(mut conn, dialect) or {
			conn.close()
			return err
		}
		if last.package == want.package {
			return Claim{
				url:     url
				conn:    conn
				current: last.binary_sha256 == want.binary_sha256 && last.seeders == want.seeders
			}
		}
		conn.close()
	}
	for n in 1 .. max_copies + 1 {
		url := db.with_database_name(base, '${name}_${n}')
		mut held := hold(url, driver) or {
			if db.failure_of(err) != .missing_database {
				return err
			}
			db.create_database(url, drivers)!
			hold(url, driver)!
		}
		if conn := held.conn {
			return Claim{
				url:  url
				conn: conn
			}
		}
	}
	return error('other test programs hold every copy of the test database, up to ${name}_${max_copies}')
}

// describe_seeders names the seeders that seed_once runs, for the build
// that records them in a copy and for a failure message.
fn describe_seeders(seeders ?[]string) string {
	names := seeders or { return 'no seeders' }
	if names.len == 0 {
		return 'every seeder'
	}
	return '`' + names.join('`, `') + '`'
}

// rebuild drops everything in a copy and runs every migration, then runs
// the seed_once seeders and commits their rows, and records the build, so
// the next run of the same tests can skip this.
fn rebuild(url string, opts laravel.Options, env map[string]string, built Build, seeders ?[]string) ! {
	mut settings := env.clone()
	settings['DATABASE_URL'] = url
	mut app := laravel.new(laravel.Options{
		...opts
		env:     settings
		testing: true
	})!
	defer {
		app.close()
	}
	ctx := app.context()
	app.fresh(ctx)!
	if names := seeders {
		seeding := app
		db.transaction(ctx, fn [seeding, names] (ctx context.Context) ! {
			seeding.seed(ctx, ...names)!
		})!
	}
	d := db.dialect_of(ctx)!
	db.exec(ctx, 'create table ${db.quote(d, build_table)} (${db.quote(d, 'package')} varchar(255) not null, ${db.quote(d,
		'binary_sha256')} varchar(255) not null, ${db.quote(d, 'seeders')} text not null)')!
	db.table(build_table).insert(ctx, {
		'package':       built.package
		'binary_sha256': built.binary_sha256
		'seeders':       built.seeders
	})!
}

// claim_copy returns the URL of this program's copy of the test database
// beside the one a URL names, such as laravel_test_1 beside laravel. The
// first test to ask locks a copy and builds it, when its tables aren't
// those of this build of the tests.
fn claim_copy(configured string, opts laravel.Options, env map[string]string, seeders ?[]string) !string {
	name := db.database_name(configured)
	if name == '' {
		return error("DATABASE_URL doesn't name a database, so there is none to make a test copy beside")
	}
	base := db.with_database_name(configured, name + '_test')
	mut state := unsafe { program }
	state.mu.lock()
	defer {
		state.mu.unlock()
	}
	seeded := describe_seeders(seeders)
	if existing := state.copies[base] {
		if existing.seeded != seeded {
			return error('this test seeds the database once with ${seeded}, but an earlier test of the program seeded it with ${existing.seeded}; give every test of a program the same seed_once, such as in a shared helper')
		}
		return existing.url
	}
	root := if opts.root != '' { os.real_path(opts.root) } else { laravel.find_root() }
	mut want := this_build(root, opts.schema, ...opts.migrations.map(it.name))!
	want = Build{
		...want
		seeders: seeded
	}
	mut claimed := claim(base, want, opts.drivers)!
	if !claimed.current {
		rebuild(claimed.url, opts, env, want, seeders) or {
			if mut conn := claimed.conn {
				conn.close()
			}
			return err
		}
	}
	state.copies[base] = &Copy{
		url:    claimed.url
		holder: claimed.conn
		seeded: seeded
	}
	return claimed.url
}

// migrate_once runs the pending migrations on a database that a test
// named itself, the first time a test of the program needs it.
fn migrate_once(url string, opts laravel.Options, env map[string]string) ! {
	mut state := unsafe { program }
	state.mu.lock()
	defer {
		state.mu.unlock()
	}
	if state.migrated[url] {
		return
	}
	mut settings := env.clone()
	settings['DATABASE_URL'] = url
	mut app := laravel.new(laravel.Options{
		...opts
		env:     settings
		testing: true
	})!
	defer {
		app.close()
	}
	app.migrate(app.context()) or {
		if db.failure_of(err) != .missing_database {
			return err
		}
		db.create_database(url, opts.drivers)!
		app.migrate(app.context())!
	}
	state.migrated[url] = true
}

// end_earlier_clients rolls back the transactions of the clients made
// before on a server database, and closes their connections: a
// transaction left open holds locks that the next test would wait for.
fn end_earlier_clients() {
	mut state := unsafe { program }
	state.mu.lock()
	earlier := state.clients.clone()
	state.clients = []&Client{}
	state.mu.unlock()
	for client in earlier {
		mut ended := unsafe { client }
		ended.close()
	}
}

fn remember_client(client &Client) {
	mut state := unsafe { program }
	state.mu.lock()
	state.clients << client
	state.mu.unlock()
}

// in_transaction puts an application inside a transaction that is never
// committed, and returns the transaction.
fn in_transaction(mut app laravel.Application) !&db.Transaction {
	mut tx := db.begin(app.context())!
	tx.as_committed()
	app.use_context(tx.context())
	return tx
}
