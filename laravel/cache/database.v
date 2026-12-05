module cache

import context
import sync
import time
import laravel.date
import laravel.db

// DatabaseStore keeps values and locks in database tables, shared by every
// server of the application. The values table has key, value and
// expiration columns; the locks table key, owner and expiration, with
// expiration a timestamp. create_tables makes them. The tables may be on
// different connections. An expiration rounds up to its connection's time
// precision, so a value lives at least its ttl.
//
// It deletes expired rows by itself about once an hour, as it writes.
// Inside a transaction on the values' connection, value writes join the
// transaction and roll back with it. Locks stay outside the caller's
// transaction, but on SQLite, so a rollback doesn't release them.
@[heap]
pub struct DatabaseStore {
	connection      string
	table           string
	lock_connection string
	lock_table      string
mut:
	mu     &sync.Mutex = sync.new_mutex()
	pruned i64 // when expired rows were last deleted, in Unix seconds
}

// new_database_store returns a DatabaseStore that keeps values in table on
// a connection, and locks in lock_table on lock_connection, such as cache
// and cache_locks; '' names the default connection.
pub fn new_database_store(connection string, table string, lock_connection string, lock_table string) &DatabaseStore {
	return &DatabaseStore{
		connection:      connection
		table:           table
		lock_connection: lock_connection
		lock_table:      lock_table
		pruned:          time.now().unix()
	}
}

fn on(ctx context.Context, connection string) context.Context {
	return if connection == '' { ctx } else { db.connection(ctx, connection) }
}

// values returns the context of a query on the values table.
fn (d &DatabaseStore) values(ctx context.Context) context.Context {
	return on(ctx, d.connection)
}

// locks returns the context of a query on the locks table. It runs outside
// any transaction open on the lock connection, so other connections see a
// lock while it's held and a rollback doesn't release it. SQLite lets one
// transaction write at a time, so a lock taken outside a transaction that
// wrote would wait for it to end: there, locks join the transaction.
fn (d &DatabaseStore) locks(ctx context.Context) !context.Context {
	lctx := on(ctx, d.lock_connection)
	database := db.from(lctx)!
	if database.dialect(d.lock_connection)! == .sqlite {
		return lctx
	}
	return db.outside(lctx)
}

// expiration returns when a row written now with ttl on a connection
// expires: rounded up to the connection's precision, which would otherwise
// cut the row's life short.
fn expiration(ctx context.Context, connection string, now time.Time, ttl time.Duration) !time.Time {
	database := db.from(ctx)!
	digits := database.time_precision(connection)!
	expires := now.add(ttl)
	truncated := db.truncate(expires, digits)
	if truncated == expires {
		return expires
	}
	mut step := i64(time.second)
	for _ in 0 .. digits {
		step /= 10
	}
	return truncated.add(time.Duration(step))
}

pub fn (mut d DatabaseStore) get(ctx context.Context, key string) !([]u8, bool) {
	rows := db.table(d.table).select('value', 'expiration').where('key', '=', key).get[CacheRow](d.values(ctx))!
	if rows.len == 0 || rows[0].expiration <= date.now(ctx) {
		return []u8{}, false
	}
	return rows[0].value.bytes(), true
}

pub fn (mut d DatabaseStore) put(ctx context.Context, key string, value []u8, ttl time.Duration) ! {
	now := date.now(ctx)
	vctx := d.values(ctx)
	row := db.row({
		'key':        db.Value(key)
		'value':      value.bytestr()
		'expiration': expiration(vctx, d.connection, now, ttl)!
	})
	db.table(d.table).upsert(vctx, [row], ['key'], none)!
	d.prune_hourly(ctx, now)
}

pub fn (mut d DatabaseStore) compare_and_swap(ctx context.Context, key string, old ?[]u8, value []u8, ttl time.Duration) !bool {
	now := date.now(ctx)
	vctx := d.values(ctx)
	expires := expiration(vctx, d.connection, now, ttl)!
	values := db.row({
		'value':      db.Value(value.bytestr())
		'expiration': expires
	})
	o := old or {
		inserted := db.table(d.table).insert_or_ignore(vctx, [
			db.row({
				'key':        db.Value(key)
				'value':      value.bytestr()
				'expiration': expires
			}),
		])!
		if inserted > 0 {
			return true
		}
		// The key has a row, which may have expired and may be replaced.
		replaced := db.table(d.table).where('key', '=', key).where('expiration', '<=', now).update(vctx,
			values)!
		if replaced == 0 {
			return false
		}
		d.prune_hourly(ctx, now)
		return true
	}
	// A MySQL text column compares by its collation, which may ignore case
	// and accents, and the swap must match the exact bytes.
	database := db.from(vctx)!
	dialect := database.dialect(d.connection)!
	current := if dialect in [.mysql, .mariadb] {
		db.raw('cast(? as binary)', o.bytestr())
	} else {
		db.Value(o.bytestr())
	}
	swapped := db.table(d.table).where('key', '=', key).where('value', '=', current).where('expiration',
		'>', now).update(vctx, values)!
	return swapped > 0
}

pub fn (mut d DatabaseStore) increment(ctx context.Context, key string, by i64) !(i64, bool) {
	mut result := &Counted{}
	table := d.table
	db.transaction(d.values(ctx), fn [table, key, by, mut result] (ctx context.Context) ! {
		rows := db.table(table).where('key', '=', key).where('expiration', '>', date.now(ctx)).lock_for_update().pluck[string](ctx,
			'value')!
		if rows.len == 0 {
			return
		}
		value, total := incremented(rows[0].bytes(), by)!
		result.total = total
		result.found = true
		db.table(table).where('key', '=', key).update(ctx, db.row({
			'value': db.Value(value.bytestr())
		}))!
	})!
	return result.total, result.found
}

struct CacheRow {
	value      string
	expiration time.Time
}

@[heap]
struct Counted {
mut:
	total i64
	found bool
}

pub fn (mut d DatabaseStore) forget(ctx context.Context, key string) ! {
	db.table(d.table).where('key', '=', key).delete(d.values(ctx))!
}

pub fn (mut d DatabaseStore) flush(ctx context.Context) ! {
	db.table(d.table).delete(d.values(ctx))!
}

pub fn (mut d DatabaseStore) acquire_lock(ctx context.Context, name string, owner string, ttl time.Duration) !bool {
	now := date.now(ctx)
	lctx := d.locks(ctx)!
	expires := expiration(lctx, d.lock_connection, now, ttl)!
	inserted := db.table(d.lock_table).insert_or_ignore(lctx, [
		db.row({
			'key':        db.Value(name)
			'owner':      owner
			'expiration': expires
		}),
	])!
	if inserted > 0 {
		return true
	}
	taken := db.table(d.lock_table).where('key', '=', name).where_group(fn [owner, now] (q db.Query) db.Query {
		return q.where('owner', '=', owner).or_where('expiration', '<=', now)
	}).update(lctx, db.row({
		'owner':      db.Value(owner)
		'expiration': expires
	}))!
	if taken == 0 {
		return false
	}
	d.prune_hourly(ctx, now)
	return true
}

pub fn (mut d DatabaseStore) release_lock(ctx context.Context, name string, owner string) !bool {
	lctx := d.locks(ctx)!
	mut q := db.table(d.lock_table).where('key', '=', name).where('expiration', '>', date.now(ctx))
	if owner != '' {
		q = q.where('owner', '=', owner)
	}
	return q.delete(lctx)! > 0
}

pub fn (mut d DatabaseStore) lock_owner(ctx context.Context, name string) !string {
	lctx := d.locks(ctx)!
	owners := db.table(d.lock_table).where('key', '=', name).where('expiration', '>', date.now(ctx)).pluck[string](lctx,
		'owner')!
	return if owners.len == 0 { '' } else { owners[0] }
}

// prune deletes every expired row of the values and locks tables.
pub fn (mut d DatabaseStore) prune(ctx context.Context) ! {
	now := date.now(ctx)
	d.mu.lock()
	d.pruned = now.unix()
	d.mu.unlock()
	d.delete_expired(ctx, now)!
}

// prune_hourly deletes the expired values and locks when an hour passed
// since it last did; of several writes that find so, one prunes. Pruning
// is housekeeping the write doesn't depend on, so a failure waits for the
// next hour's try rather than failing the write.
fn (mut d DatabaseStore) prune_hourly(ctx context.Context, now time.Time) {
	d.mu.lock()
	if now.unix() - d.pruned < 3600 {
		d.mu.unlock()
		return
	}
	d.pruned = now.unix()
	d.mu.unlock()
	d.delete_expired(ctx, now) or {}
}

fn (d &DatabaseStore) delete_expired(ctx context.Context, now time.Time) ! {
	db.table(d.table).where('expiration', '<=', now).delete(d.values(ctx)) or {
		lctx := d.locks(ctx) or { return err }
		db.table(d.lock_table).where('expiration', '<=', now).delete(lctx) or {}
		return err
	}
	lctx := d.locks(ctx)!
	db.table(d.lock_table).where('expiration', '<=', now).delete(lctx)!
}
