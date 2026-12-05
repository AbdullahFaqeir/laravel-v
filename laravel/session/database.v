module session

import context
import time
import laravel.date
import laravel.db
import laravel.schema

// DatabaseStore keeps sessions in a table, which create_table makes,
// reading them from the connection's writer.
pub struct DatabaseStore {
	connection string
	table      string
	lifetime   time.Duration
}

// new_database_store returns a store that keeps sessions in a table of a
// connection ('' for the default one).
pub fn new_database_store(connection string, table string, lifetime time.Duration) &DatabaseStore {
	return &DatabaseStore{
		connection: connection
		table:      table
		lifetime:   lifetime
	}
}

fn (d &DatabaseStore) query() db.Query {
	q := db.table(d.table)
	return if d.connection != '' { q.connection(d.connection) } else { q }
}

struct SessionRow {
	payload       string
	last_activity time.Time
}

pub fn (mut d DatabaseStore) read(ctx context.Context, id string) !string {
	rows := d.query().select('payload', 'last_activity').where('id', '=', id).get[SessionRow](db.writer(ctx))!
	if rows.len == 0 || rows[0].last_activity.unix() < d.idle_since(ctx).unix() {
		return ''
	}
	return rows[0].payload
}

pub fn (mut d DatabaseStore) write(ctx context.Context, id string, payload string, w Write) ! {
	mut row := db.Values(map[string]db.Value{})
	row['payload'] = payload
	row['last_activity'] = date.now(ctx)
	row['ip_address'] = nullable(w.ip)
	row['user_agent'] = nullable(w.user_agent)
	row['user_id'] = nullable(w.user_id)
	if w.existing {
		d.query().where('id', '=', id).update(ctx, row)!
		return
	}
	row['id'] = id
	d.query().upsert(ctx, [row], ['id'], none)!
}

fn nullable(v string) db.Value {
	return if v == '' { db.Value(db.Null{}) } else { db.Value(v) }
}

pub fn (mut d DatabaseStore) destroy(ctx context.Context, id string) ! {
	d.query().where('id', '=', id).delete(ctx)!
}

pub fn (mut d DatabaseStore) destroy_others(ctx context.Context, user_id string, except string) ! {
	d.query().where('user_id', '=', user_id).where('id', '<>', except).delete(ctx)!
}

pub fn (mut d DatabaseStore) collect_garbage(ctx context.Context) ! {
	d.query().where('last_activity', '<', d.idle_since(ctx)).delete(ctx)!
}

fn (d &DatabaseStore) idle_since(ctx context.Context) time.Time {
	return date.now(ctx).add(-d.lifetime)
}

// create_table makes the sessions table, named by SESSION_TABLE, for a
// migration.
pub fn create_table(ctx context.Context, table_name string) ! {
	name := if table_name != '' { table_name } else { 'sessions' }
	schema.create(ctx, name, fn (mut table schema.Blueprint) {
		table.string('id').primary()
		table.big_integer('user_id').nullable().index()
		table.string('ip_address').length(45).nullable()
		table.text('user_agent').nullable()
		table.long_text('payload')
		table.timestamp('last_activity').index()
	})!
}
