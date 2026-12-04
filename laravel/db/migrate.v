module db

import context
import time

// Migration is one change to your schema: a name, and a function that
// makes the change. Laravel runs each migration once on each database and
// records it in the `migrations` table. Migrations only run forward:
// to undo one, write another.
pub struct Migration {
pub:
	name string
	run  fn (ctx context.Context) ! = unsafe { nil }
	// no_transaction runs the migration outside the automatic transaction,
	// for statements that can't run in one or a backfill that commits in
	// batches.
	no_transaction bool
}

// MigrationState says whether a migration has run on a database.
pub struct MigrationState {
pub:
	name   string
	batch  int // 0 when it hasn't run
	status string
}

struct RanMigration {
	migration string
	batch     int
}

const migrations_table = 'migrations'

// check_migrations returns a problem for each migration without a name or
// a function, and for each name used twice.
pub fn check_migrations(all []Migration) []string {
	mut problems := []string{}
	mut seen := map[string]bool{}
	for m in all {
		if m.name == '' {
			problems << 'migrations: a migration has no name'
			continue
		}
		if m.run == unsafe { nil } {
			problems << 'migrations: ${m.name} has no run function'
		}
		if m.name in seen {
			problems << 'migrations: ${m.name} is listed twice'
		}
		seen[m.name] = true
	}
	return problems
}

fn ensure_migrations_table(ctx context.Context) ! {
	d := dialect_of(ctx)!
	id := match d {
		.sqlite { 'integer primary key autoincrement not null' }
		.postgres { 'serial not null primary key' }
		.mysql, .mariadb { 'int unsigned not null auto_increment primary key' }
	}
	table_name := quote(d, migrations_table)
	exec(ctx, 'create table if not exists ${table_name} (${quote(d, 'id')} ${id}, ${quote(d,
		'migration')} varchar(255) not null, ${quote(d, 'batch')} integer not null)')!
}

fn ran_migrations(ctx context.Context) ![]RanMigration {
	ensure_migrations_table(ctx)!
	return table(migrations_table).select('migration', 'batch').order_by('id').get[RanMigration](ctx)!
}

fn sorted(all []Migration) []Migration {
	mut copy := all.clone()
	copy.sort(a.name < b.name)
	return copy
}

// migrate runs every migration that hasn't run yet, in name order, and
// returns how many it ran. Each migration and its record run in one
// transaction, so on PostgreSQL and SQLite a failed migration leaves
// nothing behind. It stops at the first failure; the migrations before it
// stay applied. report is called after each migration, with how long it took.
pub fn migrate(ctx context.Context, all []Migration, report fn (name string, took time.Duration)) !int {
	problems := check_migrations(all)
	if problems.len > 0 {
		return error(problems.join('; '))
	}
	ran := ran_migrations(ctx)!
	mut done := map[string]bool{}
	mut batch := 0
	for r in ran {
		done[r.migration] = true
		if r.batch > batch {
			batch = r.batch
		}
	}
	batch++
	mut count := 0
	for m in sorted(all) {
		if m.name in done {
			continue
		}
		started := time.now()
		record := fn [m, batch] (tx context.Context) ! {
			m.run(tx)!
			table(migrations_table).insert(tx, {
				'migration': m.name
				'batch':     batch
			})!
		}
		if m.no_transaction {
			record(ctx) or { return error('migrations: ${m.name} failed: ${err.msg()}') }
		} else {
			transaction(ctx, record) or { return error('migrations: ${m.name} failed: ${err.msg()}') }
		}
		count++
		if report != unsafe { nil } {
			report(m.name, time.since(started))
		}
	}
	return count
}

// migration_states lists every migration and whether it has run, for
// migrate:status. "pending, out of order" is a pending migration older
// than one that has run; "ran, not registered" is one the database has run
// but the list no longer holds.
pub fn migration_states(ctx context.Context, all []Migration) ![]MigrationState {
	ran := ran_migrations(ctx)!
	mut batches := map[string]int{}
	mut newest := ''
	for r in ran {
		batches[r.migration] = r.batch
		if r.migration > newest {
			newest = r.migration
		}
	}
	mut names := all.map(it.name)
	for r in ran {
		if r.migration !in names {
			names << r.migration
		}
	}
	names.sort()
	registered := all.map(it.name)
	mut states := []MigrationState{}
	for name in names {
		batch := batches[name] or { 0 }
		status := if batch > 0 && name !in registered {
			'ran, not registered'
		} else if batch > 0 {
			'ran'
		} else if name < newest {
			'pending, out of order'
		} else {
			'pending'
		}
		states << MigrationState{
			name:   name
			batch:  batch
			status: status
		}
	}
	return states
}
