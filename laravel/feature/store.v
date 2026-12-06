module feature

import context
import sync
import laravel.date
import laravel.db

// pair is the key of one stored value in a store's answer: the feature's
// name and the scope's key.
pub fn pair(name string, scope string) string {
	return name + '\0' + scope
}

// split_pair returns the feature's name and the scope's key of a pair.
pub fn split_pair(key string) (string, string) {
	i := key.index('\0') or { return key, '' }
	return key[..i], key[i + 1..]
}

// Store keeps decided feature values as JSON, by feature name and scope
// key. The framework has MemoryStore and DatabaseStore, and
// laravel.Options.feature_store takes one of your own, such as on Redis.
pub interface Store {
mut:
	// get reads the stored values of every pair of features and scopes at
	// once, keyed by pair, leaving out the pairs with none: one feature and
	// one scope for a check, every feature of a scope type for all, and one
	// feature for many scopes for load.
	get(ctx context.Context, features []string, scopes []string) !map[string]string
	// add stores a value only when the pair has none, and returns true, or
	// the stored value and false when another stored one first. Checks race
	// to add, so the test and the write must be one step, such as an insert
	// that ignores a conflict on the unique key.
	add(ctx context.Context, name string, scope string, value string) !(string, bool)
	// set stores a value, over one stored before.
	set(ctx context.Context, name string, scope string, value string) !
	// update_all stores a value over every stored value of a feature, and
	// leaves the scopes without one alone.
	update_all(ctx context.Context, name string, value string) !
	// forget deletes a pair's stored value.
	forget(ctx context.Context, name string, scope string) !
	// purge deletes every stored value of the features; none deletes
	// nothing.
	purge(ctx context.Context, features []string) !
	// names returns the features with a stored value, in any order.
	names(ctx context.Context) ![]string
}

// MemoryStore keeps values in memory, for one process's life. Each
// application has a store of its own, so tests stay apart.
@[heap]
pub struct MemoryStore {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	values map[string]string
}

// new_memory_store returns an empty MemoryStore.
pub fn new_memory_store() &MemoryStore {
	return &MemoryStore{}
}

pub fn (mut m MemoryStore) get(_ context.Context, features []string, scopes []string) !map[string]string {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	mut found := map[string]string{}
	for name in features {
		for scope in scopes {
			key := pair(name, scope)
			if value := m.values[key] {
				found[key] = value
			}
		}
	}
	return found
}

pub fn (mut m MemoryStore) add(_ context.Context, name string, scope string, value string) !(string, bool) {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	key := pair(name, scope)
	if earlier := m.values[key] {
		return earlier, false
	}
	m.values[key] = value
	return '', true
}

pub fn (mut m MemoryStore) set(_ context.Context, name string, scope string, value string) ! {
	m.mu.lock()
	m.values[pair(name, scope)] = value
	m.mu.unlock()
}

pub fn (mut m MemoryStore) update_all(_ context.Context, name string, value string) ! {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	for key in m.values.keys() {
		stored_name, _ := split_pair(key)
		if stored_name == name {
			m.values[key] = value
		}
	}
}

pub fn (mut m MemoryStore) forget(_ context.Context, name string, scope string) ! {
	m.mu.lock()
	m.values.delete(pair(name, scope))
	m.mu.unlock()
}

pub fn (mut m MemoryStore) purge(_ context.Context, features []string) ! {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	for key in m.values.keys() {
		name, _ := split_pair(key)
		if name in features {
			m.values.delete(key)
		}
	}
}

pub fn (mut m MemoryStore) names(_ context.Context) ![]string {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	mut names := []string{}
	for key, _ in m.values {
		name, _ := split_pair(key)
		if name !in names {
			names << name
		}
	}
	return names
}

// DatabaseStore keeps values in a table with name, scope, value,
// created_at and updated_at columns, and a unique index on name and scope;
// create_table makes it. Inside a transaction on the store's connection,
// writes join the transaction and roll back with it.
pub struct DatabaseStore {
	connection string
	table      string
}

// new_database_store returns a DatabaseStore of a table, such as features,
// on a connection; '' names the default one.
pub fn new_database_store(connection string, table string) &DatabaseStore {
	return &DatabaseStore{
		connection: connection
		table:      table
	}
}

fn (d &DatabaseStore) on(ctx context.Context) context.Context {
	return if d.connection == '' { ctx } else { db.connection(ctx, d.connection) }
}

struct FeatureRow {
	name  string
	scope string
	value string
}

pub fn (mut d DatabaseStore) get(ctx context.Context, features []string, scopes []string) !map[string]string {
	rows := db.table(d.table).select('name', 'scope', 'value').where_in('name', features).where_in('scope',
		scopes).get[FeatureRow](d.on(ctx))!
	mut found := map[string]string{}
	for r in rows {
		found[pair(r.name, r.scope)] = r.value
	}
	return found
}

// add inserts the value unless a row has the pair, and reads the row that
// won a conflict; it tries three times when that row keeps being deleted.
pub fn (mut d DatabaseStore) add(ctx context.Context, name string, scope string, value string) !(string, bool) {
	qctx := d.on(ctx)
	for _ in 0 .. 3 {
		inserted := db.table(d.table).insert_or_ignore(qctx, [row(ctx, name, scope, value)])!
		if inserted > 0 {
			return '', true
		}
		// A locking read sees the row that won even when it's newer than
		// the snapshot of the transaction it runs in.
		earlier := db.table(d.table).where('name', '=', name).where('scope', '=', scope).shared_lock().pluck[string](qctx,
			'value')!
		if earlier.len > 0 {
			return earlier[0], false
		}
	}
	return error("feature: can't store the value of ${name} for ${scope}: another process keeps deleting it")
}

pub fn (mut d DatabaseStore) set(ctx context.Context, name string, scope string, value string) ! {
	db.table(d.table).upsert(d.on(ctx), [row(ctx, name, scope, value)], ['name', 'scope'],
		['value', 'updated_at'])!
}

pub fn (mut d DatabaseStore) update_all(ctx context.Context, name string, value string) ! {
	db.table(d.table).where('name', '=', name).update(d.on(ctx), db.row({
		'value':      db.Value(value)
		'updated_at': date.now(ctx)
	}))!
}

pub fn (mut d DatabaseStore) forget(ctx context.Context, name string, scope string) ! {
	db.table(d.table).where('name', '=', name).where('scope', '=', scope).delete(d.on(ctx))!
}

pub fn (mut d DatabaseStore) purge(ctx context.Context, features []string) ! {
	if features.len == 0 {
		return
	}
	db.table(d.table).where_in('name', features).delete(d.on(ctx))!
}

pub fn (mut d DatabaseStore) names(ctx context.Context) ![]string {
	return db.table(d.table).distinct().pluck[string](d.on(ctx), 'name')
}

// row is the row that stores a value.
fn row(ctx context.Context, name string, scope string, value string) db.Values {
	now := date.now(ctx)
	return db.row({
		'name':       db.Value(name)
		'scope':      scope
		'value':      value
		'created_at': now
		'updated_at': now
	})
}
