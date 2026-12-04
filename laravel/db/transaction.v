module db

import context

@[heap]
struct Tx {
mut:
	conn  Conn
	pool  &Pool = unsafe { nil }
	depth int
	ended bool
	after []fn ()
}

// Outside marks a context whose queries leave the transaction.
struct Outside {}

fn tx_key(name string) string {
	return 'laravel.db.tx.' + name
}

const transaction_ended = 'db: the transaction has ended; a query that outlives it needs db.outside(ctx)'

// tx_from returns the transaction a context is in, on a connection. The
// caller checks whether it has ended: its connection is gone by then.
fn tx_from(ctx context.Context, name string) ?&Tx {
	v := ctx.value(tx_key(name)) or { return none }
	if v is &Tx {
		return v
	}
	return none
}

fn begin_statement(dialect Dialect) string {
	return match dialect {
		// "immediate" takes the write lock up front, so two transactions
		// can't deadlock when both turn from reading to writing.
		.sqlite { 'begin immediate' }
		.mysql, .mariadb { 'start transaction' }
		.postgres { 'begin' }
	}
}

// transaction runs work inside a database transaction. It commits when
// work returns, and rolls back when work fails or panics. work receives a
// context that is in the transaction, and every query run with it joins.
//
// Called with a context that is already in a transaction, it makes a
// savepoint: when the inner work fails, only its writes roll back.
pub fn transaction(ctx context.Context, work fn (ctx context.Context) !) ! {
	d := from(ctx)!
	name := connection_name(ctx, d)
	if mut outer := tx_from(ctx, name) {
		if outer.ended {
			return error(transaction_ended)
		}
		outer.depth++
		savepoint := 'laravel_${outer.depth}'
		outer.conn.exec('savepoint ${savepoint}', []Value{}) or {
			outer.depth--
			return wrap(err, 'savepoint')
		}
		work(ctx) or {
			outer.conn.exec('rollback to savepoint ${savepoint}', []Value{}) or {}
			outer.conn.exec('release savepoint ${savepoint}', []Value{}) or {}
			outer.depth--
			return err
		}
		outer.depth--
		outer.conn.exec('release savepoint ${savepoint}', []Value{}) or {
			return wrap(err, 'release savepoint')
		}
		return
	}
	mut pool := d.pool(name)!
	mut conn := pool.acquire()!
	conn.exec(begin_statement(pool.dialect), []Value{}) or {
		pool.release(conn)
		return wrap(err, 'begin')
	}
	mut tx := &Tx{
		conn: conn
		pool: pool
	}
	inner := context.with_value(ctx, tx_key(name), context.Any(tx))
	mut settled := false
	defer {
		// A panic in work unwinds through here.
		if !settled {
			tx.ended = true
			conn.exec('rollback', []Value{}) or {}
			pool.release(conn)
		}
	}
	work(inner) or {
		settled = true
		tx.ended = true
		conn.exec('rollback', []Value{}) or {}
		pool.release(conn)
		return err
	}
	settled = true
	tx.ended = true
	conn.exec('commit', []Value{}) or {
		conn.exec('rollback', []Value{}) or {}
		pool.release(conn)
		return wrap(err, 'commit')
	}
	pool.release(conn)
	for callback in tx.after {
		callback()
	}
}

// in_transaction reports whether a context's queries run in a transaction.
pub fn in_transaction(ctx context.Context) bool {
	d := from(ctx) or { return false }
	tx := tx_from(ctx, connection_name(ctx, d)) or { return false }
	return !tx.ended
}

// after_commit runs work once the transaction the context is in commits,
// and never if it rolls back: for sending an email or queueing a job about
// rows that must exist first. Outside a transaction, it runs at once.
pub fn after_commit(ctx context.Context, work fn ()) {
	d := from(ctx) or {
		work()
		return
	}
	mut tx := tx_from(ctx, connection_name(ctx, d)) or {
		work()
		return
	}
	if tx.ended {
		work()
		return
	}
	tx.after << work
}

// outside returns a copy of the context whose queries run outside the
// transaction, for a write that must survive a rollback. On SQLite in
// memory there is only one connection, so make such a write before the
// transaction begins or after it ends.
pub fn outside(ctx context.Context) context.Context {
	d := from(ctx) or { return ctx }
	return context.with_value(ctx, tx_key(connection_name(ctx, d)), context.Any(Outside{}))
}
