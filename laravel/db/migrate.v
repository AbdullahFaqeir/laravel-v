module db

import context

// Migration is one change to your schema: a name, and a function that
// makes the change. Laravel runs each migration once on each database, in
// name order, and records it in the `migrations` table. Migrations only
// run forward: to undo one, write another.
pub struct Migration {
pub:
	// name identifies the migration in the migrations table. A name that
	// starts with the time makes migrations run in the order you wrote them.
	name string
	// run makes the change. Its context is in a transaction that also
	// records the migration, so everything it does rolls back together
	// when it fails. On MySQL and MariaDB, a statement that changes a
	// table commits by itself, so a migration that fails can leave its
	// earlier statements applied.
	run fn (ctx context.Context) ! = unsafe { nil }
	// no_transaction runs the migration outside a transaction, for
	// statements that can't run in one. Each statement commits by itself,
	// and the migration is recorded only when run succeeds, so write such
	// a migration so that it can run again.
	no_transaction bool
}

// Migrator runs the migrations that a database hasn't run yet:
//
//	ran := db.Migrator{migrations: migrations.all}.migrate(ctx)!
pub struct Migrator {
pub:
	// migrations lists the application's migrations, in any order.
	migrations []Migration
	// starting is called with each migration's name just before it runs.
	starting fn (name string) = unsafe { nil }
	// schema is a schema dump that migrate and fresh load into a database
	// whose migrations table has no rows, such as a new database, before
	// they run the migrations that are still pending. Loading drops the
	// migrations table first, since the dump makes it with the rows of the
	// migrations it squashes.
	schema ?SchemaDump
	// loading is called with the dump's path just before it loads.
	loading fn (path string) = unsafe { nil }
}

// MigrationStatus says whether a migration has run, and whether the
// application still lists it.
pub struct MigrationStatus {
pub:
	name string
	// batch is the batch the migration ran in, or 0 when it is pending.
	batch int
	// registered is false for a migration the database has run that the
	// application no longer lists, such as one that was renamed or removed.
	registered bool
}

struct MigrationRecord {
	migration string
	batch     int
}

// RanElsewhere is a migration that another process ran while this one
// waited for the database's lock.
struct RanElsewhere {
	Error
}

fn (e RanElsewhere) msg() string {
	return 'db: the migration ran in another process'
}

const migrations_table = 'migrations'

// The PostgreSQL advisory lock that migrate holds: "laravel" in ASCII.
const migration_lock = i64(0x6c61726176656c)

// check_migrations returns a problem for each migration without a name or
// a function, and for each name used twice.
pub fn check_migrations(all []Migration) []string {
	mut problems := []string{}
	mut seen := map[string]bool{}
	for m in all {
		if m.name == '' {
			problems << 'db: a migration has no name'
			continue
		}
		if m.run == unsafe { nil } {
			problems << 'db: the migration `${m.name}` has no run function'
		}
		if m.name in seen {
			problems << 'db: two migrations are named `${m.name}`'
		}
		seen[m.name] = true
	}
	return problems
}

fn (m Migrator) check() ! {
	problems := check_migrations(m.migrations)
	if problems.len > 0 {
		return error(problems[0])
	}
}

// migrate runs every pending migration in name order and returns how many
// it ran. The migrations of one call share a batch number. When one
// fails, migrate stops, and the ones before it stay applied.
//
// migrate holds a lock in the database while it runs, so two deployments
// at once don't run a migration twice: an advisory lock on PostgreSQL, a
// named lock on MySQL and MariaDB (which takes a second connection), and
// on SQLite the write lock of each migration's transaction.
pub fn (m Migrator) migrate(given context.Context) !int {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := writer(given)
	return m.run_all(ctx, false)
}

// fresh drops every table and view in the database, then runs every
// migration from the start, and returns how many it ran. On PostgreSQL it
// also drops the types (enums included), domains, functions, procedures
// and sequences that no table owns, so migrations can create them again.
// It leaves extensions and what they own.
pub fn (m Migrator) fresh(given context.Context) !int {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := writer(given)
	return m.run_all(ctx, true)
}

fn (m Migrator) run_all(ctx context.Context, fresh bool) !int {
	mut held := m.lock(ctx)!
	defer {
		held.release()
	}
	if fresh {
		drop_all_tables(ctx)!
		if dialect_of(ctx)! == .postgres {
			drop_postgres_objects(ctx)!
		}
	}
	create_migrations_table(ctx)!
	mut ran := ran_migrations(ctx)!
	if squash := m.schema {
		if ran.len == 0 {
			if m.loading != unsafe { nil } {
				m.loading(squash.path)
			}
			table_gone := 'drop table if exists ${quote(dialect_of(ctx)!, migrations_table)}'
			exec(ctx, table_gone) or {
				return error('loading the schema dump `${squash.path}` failed: ${err.msg()}')
			}
			load_schema(ctx, squash) or {
				return error('loading the schema dump `${squash.path}` failed: ${err.msg()}')
			}
			// A dump without migration data may have no migrations table.
			create_migrations_table(ctx)!
			ran = ran_migrations(ctx)!
		}
	}
	mut batch := 1
	for _, record in ran {
		if record.batch + 1 > batch {
			batch = record.batch + 1
		}
	}
	mut count := 0
	for migration in sorted(m.migrations) {
		if migration.name in ran {
			continue
		}
		if m.starting != unsafe { nil } {
			m.starting(migration.name)
		}
		run_migration(ctx, migration, batch) or {
			if err is RanElsewhere {
				continue
			}
			return error('migration `${migration.name}` failed: ${err.msg()}')
		}
		count++
	}
	return count
}

fn record_migration(ctx context.Context, name string, batch int) ! {
	table(migrations_table).insert(ctx, {
		'migration': name
		'batch':     batch
	})!
}

// run_migration runs one migration and records it with the batch number.
fn run_migration(ctx context.Context, migration Migration, batch int) ! {
	if migration.no_transaction {
		migration.run(ctx)!
		record_migration(ctx, migration.name, batch)!
		return
	}
	work := fn [migration, batch] (tx context.Context) ! {
		// On SQLite, the transaction's write lock is what keeps two
		// processes from running one migration, so the record is read
		// again under it.
		if table(migrations_table).where_eq('migration', migration.name).exists(tx)! {
			return RanElsewhere{}
		}
		migration.run(tx)!
		record_migration(tx, migration.name, batch)!
	}
	if dialect_of(ctx)! == .sqlite {
		// SQLite's guide to schema changes turns foreign key checks off,
		// so that dropping or rebuilding a table doesn't delete the rows
		// that refer to it. The checks run once, before the commit.
		return sqlite_without_foreign_keys(ctx, true, work)
	}
	return transaction(ctx, work)
}

// create_migrations_table creates the migrations table, with Laravel's
// columns, when it doesn't exist.
fn create_migrations_table(ctx context.Context) ! {
	if has_table(ctx, migrations_table)! {
		return
	}
	d := dialect_of(ctx)!
	columns := match d {
		.sqlite { '"id" integer primary key autoincrement not null, "migration" varchar not null, "batch" integer not null' }
		.postgres { '"id" serial not null primary key, "migration" varchar(255) not null, "batch" integer not null' }
		.mysql, .mariadb { '`id` int unsigned not null auto_increment primary key, `migration` varchar(255) not null, `batch` int not null' }
	}
	exec(ctx, 'create table if not exists ${quote(d, migrations_table)} (${columns})')!
}

// ran_migrations returns the migrations the database has run, by name.
fn ran_migrations(ctx context.Context) !map[string]MigrationRecord {
	records := table(migrations_table).select('migration', 'batch').order_by('id').get[MigrationRecord](ctx)!
	mut ran := map[string]MigrationRecord{}
	for record in records {
		ran[record.migration] = record
	}
	return ran
}

fn sorted(all []Migration) []Migration {
	mut ordered := all.clone()
	ordered.sort(a.name < b.name)
	return ordered
}

// status returns every migration the application lists or the database
// has run, in name order. It changes nothing in the database.
pub fn (m Migrator) status(given context.Context) ![]MigrationStatus {
	// A read replica may lag behind the table changes, so this reads the
	// writer.
	ctx := writer(given)
	m.check()!
	mut ran := map[string]MigrationRecord{}
	if has_table(ctx, migrations_table)! {
		ran = ran_migrations(ctx)!.clone()
	}
	mut statuses := []MigrationStatus{}
	for migration in m.migrations {
		statuses << MigrationStatus{
			name:       migration.name
			batch:      ran[migration.name].batch
			registered: true
		}
		ran.delete(migration.name)
	}
	for name, record in ran {
		statuses << MigrationStatus{
			name:  name
			batch: record.batch
		}
	}
	statuses.sort(a.name < b.name)
	return statuses
}

// MigrationLock is the lock that migrate holds while it runs.
struct MigrationLock {
mut:
	pool    &Pool = unsafe { nil }
	conn    ?Conn
	release string
}

// lock takes the migration lock on a connection of its own, in a
// transaction, and returns what releases it. SQLite has no lock that
// outlives a transaction, so there each migration's transaction holds the
// write lock instead.
fn (m Migrator) lock(ctx context.Context) !MigrationLock {
	m.check()!
	d := from(ctx)!
	name := connection_name(ctx, d)
	if _ := tx_from(ctx, name) {
		return error('db: migrations need a connection pool, but this context is in a transaction')
	}
	mut pool := d.pool(name)!
	mut acquire := ''
	mut release := ''
	match pool.dialect {
		.postgres {
			// A pooler such as PgBouncer can run a session lock's unlock
			// on another server connection and leave the lock held. A
			// transaction keeps one server connection, and its lock ends
			// with it. The transaction sits idle while the migrations
			// run, so it turns off the idle-in-transaction timeout.
			acquire = "select 1 from set_config('idle_in_transaction_session_timeout', '0', true), pg_advisory_xact_lock(${migration_lock})"
		}
		.mysql, .mariadb {
			// A named lock is server-wide, so its name includes the database.
			lock_name := "left(concat('laravel_migrations:', database()), 64)"
			acquire = 'select get_lock(${lock_name}, 86400)'
			release = 'select release_lock(${lock_name})'
		}
		.sqlite {
			return MigrationLock{}
		}
	}
	if pool.size == 1 {
		return error('db: migrations need two or more connections, one of them to hold the migration lock: set DB_MAX_CONNECTIONS to 2 or more')
	}
	mut conn := pool.acquire()!
	start := begin_statement(pool.dialect)
	conn.exec(start, []Value{}) or {
		pool.discard(mut conn)
		return wrap(err, start)
	}
	// pg_advisory_xact_lock waits as long as it takes, and get_lock
	// returns 0 when its wait times out.
	locked := conn.query(acquire, []Value{}) or {
		conn.exec('rollback', []Value{}) or {}
		pool.discard(mut conn)
		return wrap(err, acquire)
	}
	found := locked.rows
	if found.len == 0 || found[0].values.len == 0 || found[0].values[0].i64_or(0) != 1 {
		conn.exec('rollback', []Value{}) or {}
		pool.release(conn)
		return error('db: another migrate held the migration lock for a day')
	}
	return MigrationLock{
		pool:    pool
		conn:    conn
		release: release
	}
}

fn (mut l MigrationLock) release() {
	mut conn := l.conn or { return }
	l.conn = none
	mut clean := true
	if l.release != '' {
		conn.query(l.release, []Value{}) or { clean = false }
	}
	conn.exec('rollback', []Value{}) or { clean = false }
	if clean {
		l.pool.release(conn)
	} else {
		// The lock stays with the connection, so the pool mustn't keep it.
		l.pool.discard(mut conn)
	}
}
