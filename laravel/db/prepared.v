module db

import context
import strings
import time
import laravel.date

// PreparedStatement is a statement the database prepared once, to run
// many times with other values: see statement.
@[heap]
pub struct PreparedStatement {
	name string
mut:
	// sql is the statement as the database reads it, with its dialect's
	// placeholders.
	sql string
	// tx is the transaction it was prepared in, whose connection holds it;
	// outside a transaction each run prepares it on a pooled connection.
	tx     &Transaction = unsafe { nil }
	driver ?Statement
	closed bool
}

// statement prepares a statement written with `?` placeholders, as the Go
// port's PrepareContext does for code that runs one statement many times:
//
//	mut insert := db.statement(r, 'insert into notes (body) values (?)')!
//	defer {
//		insert.close()
//	}
//	for body in bodies {
//		insert.exec(r, body)!
//	}
//
// In a transaction, it is prepared on the transaction's connection, takes
// turns with the transaction's other work, and closes when the
// transaction or savepoint ends. Outside one, each run prepares it on a
// connection of the pool. Its values are plain values: lists, raw SQL and
// subqueries are written into a statement, so use db.select or db.exec
// for those.
pub fn statement(ctx context.Context, stmt string) !&PreparedStatement {
	d := from(ctx)!
	name := connection_name(ctx, d)
	dialect := d.dialect(name)!
	mut p := &PreparedStatement{
		name: name
		sql:  rebind(dialect, stmt)
	}
	if mut tx := tx_from(ctx, name) {
		if tx.ended {
			return error(transaction_ended)
		}
		mut hold := tx.level.take(ctx, .statement)!
		defer {
			hold.release()
		}
		if tx.ended {
			return error(transaction_ended)
		}
		tx.core.mu.lock()
		mut conn := tx.core.conn
		driver := conn.prepare(p.sql) or {
			tx.core.mu.unlock()
			return wrap(err, p.sql)
		}
		tx.core.mu.unlock()
		p.tx = tx
		p.driver = driver
		tx.statements << p
	}
	return p
}

// rebind writes a statement's `?` placeholders as its dialect's: `$1`,
// `$2` and so on on PostgreSQL. `??` is a literal question mark, and question marks
// inside quotes are left alone.
fn rebind(dialect Dialect, stmt string) string {
	if !stmt.contains('?') {
		return stmt
	}
	mut out := strings.new_builder(stmt.len + 8)
	mut quoted := u8(0)
	mut n := 0
	mut i := 0
	for i < stmt.len {
		c := stmt[i]
		if quoted != 0 {
			if c == quoted {
				quoted = 0
			}
			out.write_u8(c)
		} else if c == `'` || c == `"` || c == `\`` {
			quoted = c
			out.write_u8(c)
		} else if c == `?` && i + 1 < stmt.len && stmt[i + 1] == `?` {
			out.write_u8(`?`)
			i++
		} else if c == `?` {
			n++
			out.write_string(placeholder(dialect, n))
		} else {
			out.write_u8(c)
		}
		i++
	}
	return out.str()
}

// values readies a run's values as a query's are readied.
fn (p &PreparedStatement) values(ctx context.Context, pool &Pool, args []Value) ![]Value {
	mut bound := []Value{cap: args.len}
	for arg in args {
		match arg {
			List, Raw, Query, Excluded {
				return error('db: a prepared statement binds plain values; write lists, raw SQL and subqueries with db.select or db.exec')
			}
			else {
				bound << normalize(arg)
			}
		}
	}
	return settle(ctx, bound, pool.digits, fn [ctx] () time.Time {
		return date.now(ctx)
	})
}

// Outcome is what one run of a prepared statement gave.
struct Outcome {
	set    RowSet
	result Result
}

// run runs the statement once: rows when query is true, or a statement's
// result.
fn (mut p PreparedStatement) run(ctx context.Context, args []Value, query bool) !Outcome {
	if p.closed {
		return error('db: the prepared statement is closed')
	}
	if p.tx != unsafe { nil } {
		return p.run_in_transaction(ctx, args, query)
	}
	d := from(ctx)!
	mut configured := d.pool(p.name)!
	mut pool := configured.route(ctx, p.sql)
	mut conn := pool.acquire()!
	mut broken := false
	defer {
		if broken {
			pool.discard(mut conn)
		} else {
			pool.release(conn)
		}
	}
	bound := p.values(ctx, pool, args)!
	if stopped := canceled(ctx) {
		return stopped
	}
	start := time.now()
	watching := watch(ctx, conn)
	mut driver := conn.prepare(p.sql) or {
		unwatch(watching)
		broken = lost(err)
		pool.finish(ctx, p.sql, start, err)
		return stopped_or(ctx, err, p.sql)
	}
	defer {
		driver.close()
	}
	outcome := run_driver(mut driver, bound, query) or {
		unwatch(watching)
		broken = lost(err) || (canceled(ctx) != none && pool.dialect in [.mysql, .mariadb])
		pool.finish(ctx, p.sql, start, err)
		return stopped_or(ctx, err, p.sql)
	}
	unwatch(watching)
	pool.listen(ctx, p.sql, start)
	return outcome
}

fn (mut p PreparedStatement) run_in_transaction(ctx context.Context, args []Value, query bool) !Outcome {
	mut tx := p.tx
	if tx.ended {
		return error(transaction_ended)
	}
	mut hold := tx.level.take(ctx, .statement)!
	defer {
		hold.release()
	}
	if tx.ended {
		return error(transaction_ended)
	}
	bound := p.values(ctx, tx.core.pool, args)!
	if stopped := canceled(ctx) {
		return stopped
	}
	mut driver := p.driver or { return error('db: the prepared statement is closed') }
	tx.core.mu.lock()
	if tx.core.guarded && tx.depth == 1 {
		tx.core.guard()
	}
	start := time.now()
	watching := watch(ctx, tx.core.conn)
	outcome := run_driver(mut driver, bound, query) or {
		unwatch(watching)
		if lost(err) {
			tx.core.broken = true
		}
		tx.core.mu.unlock()
		tx.core.pool.finish(ctx, p.sql, start, err)
		return stopped_or(ctx, err, p.sql)
	}
	unwatch(watching)
	tx.core.mu.unlock()
	tx.core.pool.listen(ctx, p.sql, start)
	return outcome
}

fn run_driver(mut driver Statement, bound []Value, query bool) !Outcome {
	if query {
		return Outcome{
			set: driver.query(bound)!
		}
	}
	return Outcome{
		result: driver.exec(bound)!
	}
}

fn lost(err IError) bool {
	if err is DriverError {
		return err.failure == .lost_connection
	}
	return false
}

// stopped_or returns the context's cancellation when it stopped the
// statement, and otherwise the statement's error.
fn stopped_or(ctx context.Context, err IError, stmt string) IError {
	if stopped := canceled(ctx) {
		return stopped
	}
	return wrap(err, stmt)
}

// rows runs the statement and returns its rows as they came.
pub fn (mut p PreparedStatement) rows(ctx context.Context, args ...Value) ![]Row {
	return stamp(p.run(ctx, args, true)!.set, ctx).rows
}

// select runs the statement and returns every row as a T, as db.select
// does.
pub fn (mut p PreparedStatement) select[T](ctx context.Context, args ...Value) ![]T {
	set := stamp(p.run(ctx, args, true)!.set, ctx)
	return read_set[T](set, Source{})
}

// select_one runs the statement and returns its first row as a T. No row
// is a NotFoundError.
pub fn (mut p PreparedStatement) select_one[T](ctx context.Context, args ...Value) !T {
	set := stamp(p.run(ctx, args, true)!.set, ctx)
	if set.rows.len == 0 {
		return NotFoundError{}
	}
	return read[T](set.rows[0], Source{})
}

// stream runs the statement and reads its rows one at a time, as
// db.stream does. In a transaction, its rows are read whole first, so the
// transaction's connection is free for its other work.
pub fn (mut p PreparedStatement) stream(ctx context.Context, args ...Value) !&Stream {
	if p.closed {
		return error('db: the prepared statement is closed')
	}
	if p.tx != unsafe { nil } {
		set := p.run(ctx, args, true)!.set
		return &Stream{
			session: Session{
				dialect: p.tx.core.pool.dialect
				ctx:     ctx
				tx:      p.tx
				pool:    p.tx.core.pool
			}
			rows:    &BufferedRows{
				set: set
			}
			stmt:    p.sql
			quiet:   true
		}
	}
	d := from(ctx)!
	mut configured := d.pool(p.name)!
	mut pool := configured.route(ctx, p.sql)
	conn := pool.acquire()!
	mut s := Session{
		dialect: pool.dialect
		ctx:     ctx
		conn:    conn
		pool:    pool
	}
	bound := p.values(ctx, pool, args) or {
		s.close()
		return err
	}
	s.begin_statement(.cursor) or {
		s.close()
		return err
	}
	start := time.now()
	mut driver := s.conn.prepare(p.sql) or {
		s.end_statement()
		failure := s.failed(err, p.sql)
		s.close()
		return failure
	}
	rows := driver.stream(bound) or {
		driver.close()
		s.end_statement()
		failure := s.failed(err, p.sql)
		s.close()
		return failure
	}
	return &Stream{
		session:   s
		rows:      rows
		stmt:      p.sql
		start:     start
		statement: driver
	}
}

// BufferedRows are rows read whole, handed out one at a time.
@[heap]
struct BufferedRows {
	set RowSet
mut:
	at int = -1
}

fn (r &BufferedRows) columns() []string {
	return r.set.columns
}

fn (mut r BufferedRows) next() !bool {
	r.at++
	return r.at < r.set.rows.len
}

fn (r &BufferedRows) row() Row {
	return r.set.rows[r.at]
}

fn (mut r BufferedRows) close() {
	r.at = r.set.rows.len
}

// exec runs the statement and returns what it changed.
pub fn (mut p PreparedStatement) exec(ctx context.Context, args ...Value) !Result {
	return p.run(ctx, args, false)!.result
}

// close frees the statement. A transaction's statements close when it
// ends.
pub fn (mut p PreparedStatement) close() {
	if p.closed {
		return
	}
	p.closed = true
	if mut driver := p.driver {
		if p.tx != unsafe { nil } && !p.tx.ended {
			p.tx.core.mu.lock()
			driver.close()
			p.tx.core.mu.unlock()
		} else if p.tx == unsafe { nil } {
			driver.close()
		}
	}
	p.driver = none
}

// close_statements closes the statements prepared in a transaction or a
// savepoint, which end with it.
fn (mut t Transaction) close_statements() {
	for mut p in t.statements {
		if !p.closed {
			p.closed = true
			if mut driver := p.driver {
				t.core.mu.lock()
				driver.close()
				t.core.mu.unlock()
			}
			p.driver = none
		}
	}
	t.statements = []&PreparedStatement{}
}
