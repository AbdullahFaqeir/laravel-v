module db

import context
import strings

// Session is where a statement runs: the transaction the context is in, or
// a connection borrowed from the pool for one statement.
struct Session {
	dialect Dialect
mut:
	conn   Conn
	pool   &Pool        = unsafe { nil }
	tx     &Transaction = unsafe { nil }
	broken bool
}

fn open_session(ctx context.Context) !Session {
	d := from(ctx)!
	name := connection_name(ctx, d)
	if tx := tx_from(ctx, name) {
		if tx.ended {
			return error(transaction_ended)
		}
		return Session{
			dialect: tx.core.pool.dialect
			conn:    tx.core.conn
			pool:    tx.core.pool
			tx:      tx
		}
	}
	mut pool := d.pool(name)!
	conn := pool.acquire()!
	return Session{
		dialect: pool.dialect
		conn:    conn
		pool:    pool
	}
}

// begin_statement makes the session ready to run one statement. In a
// transaction, statements take turns on its connection.
fn (mut s Session) begin_statement() {
	if s.tx == unsafe { nil } {
		return
	}
	s.tx.core.mu.lock()
	if s.tx.core.guarded && s.tx.depth == 1 {
		s.tx.core.guard()
	}
}

fn (mut s Session) end_statement() {
	if s.tx != unsafe { nil } {
		s.tx.core.mu.unlock()
	}
}

// failed remembers a connection that broke, so the pool doesn't keep it.
fn (mut s Session) failed(err IError) {
	if err is DriverError {
		if err.failure == .lost_connection {
			s.broken = true
			if s.tx != unsafe { nil } {
				s.tx.core.broken = true
			}
		}
	}
}

fn (mut s Session) query(stmt string, args []Value) ![]Row {
	s.begin_statement()
	found := s.conn.query(stmt, args) or {
		s.failed(err)
		s.end_statement()
		return wrap(err, stmt)
	}
	s.end_statement()
	return found
}

fn (mut s Session) exec(stmt string, args []Value) !Result {
	s.begin_statement()
	result := s.conn.exec(stmt, args) or {
		s.failed(err)
		s.end_statement()
		return wrap(err, stmt)
	}
	s.end_statement()
	return result
}

fn (mut s Session) script(stmt string) ! {
	s.begin_statement()
	s.conn.script(stmt) or {
		s.failed(err)
		s.end_statement()
		return wrap(err, stmt)
	}
	s.end_statement()
}

fn (mut s Session) close() {
	if s.tx != unsafe { nil } {
		return
	}
	if s.broken {
		s.pool.discard(mut s.conn)
	} else {
		s.pool.release(s.conn)
	}
}

// dialect_of returns the SQL dialect of the database a context's queries use.
pub fn dialect_of(ctx context.Context) !Dialect {
	d := from(ctx)!
	return d.dialect(connection_name(ctx, d))
}

// prepare makes a statement ready for a dialect: each `?` becomes `$1`,
// `$2`... on PostgreSQL, a list fills its `?` with one placeholder per
// item, and `??` is a literal question mark. Question marks inside quotes
// are left alone. It returns the statement and the values to bind.
pub fn prepare(dialect Dialect, stmt string, args []Value) !(string, []Value) {
	if !stmt.contains('?') {
		if args.len > 0 {
			return error('db: ${args.len} values were bound, but the query has no ? placeholders')
		}
		return stmt, []Value{}
	}
	mut out := strings.new_builder(stmt.len + 16)
	mut bound := []Value{cap: args.len}
	mut next := 0
	mut quoted := u8(0)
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
			if next >= args.len {
				return error('db: the query has more ? placeholders than the ${args.len} values bound')
			}
			arg := args[next]
			next++
			if arg is Raw {
				return error('db: a raw expression can only be a value in an update')
			}
			if arg is List {
				if arg.items.len == 0 {
					return error("db: an empty list can't fill a placeholder, because `in ()` isn't valid SQL")
				}
				for n, item in arg.items {
					if n > 0 {
						out.write_string(', ')
					}
					bound << normalize(item)
					out.write_string(placeholder(dialect, bound.len))
				}
			} else {
				bound << normalize(arg)
				out.write_string(placeholder(dialect, bound.len))
			}
		} else {
			out.write_u8(c)
		}
		i++
	}
	if next != args.len {
		return error('db: ${args.len} values were bound, but the query has only ${next} ? placeholders')
	}
	return out.str(), bound
}

fn placeholder(dialect Dialect, n int) string {
	return if dialect == .postgres { '$${n}' } else { '?' }
}

fn run_query(ctx context.Context, stmt string, args []Value) ![]Row {
	mut s := open_session(ctx)!
	defer {
		s.close()
	}
	final, bound := prepare(s.dialect, stmt, args)!
	return s.query(final, bound)
}

fn run_exec(ctx context.Context, stmt string, args []Value) !Result {
	mut s := open_session(ctx)!
	defer {
		s.close()
	}
	final, bound := prepare(s.dialect, stmt, args)!
	return s.exec(final, bound)
}

// rows runs a query and returns its rows as they came, without mapping
// them to a type.
pub fn rows(ctx context.Context, stmt string, args ...Value) ![]Row {
	return run_query(ctx, stmt, args)
}

// select runs a query and returns every row as a T: a struct, filled by
// column names, or a plain value read from the first column.
//
//	users := db.select[User](r, 'select * from users where votes > ?', 100)!
//	emails := db.select[string](r, 'select email from users')!
pub fn select[T](ctx context.Context, stmt string, args ...Value) ![]T {
	found := run_query(ctx, stmt, args)!
	mut out := []T{cap: found.len}
	for row in found {
		out << read[T](row, false)!
	}
	return out
}

// select_one returns the first row. No row is a NotFoundError, which
// answers with a 404.
pub fn select_one[T](ctx context.Context, stmt string, args ...Value) !T {
	found := run_query(ctx, stmt, args)!
	if found.len == 0 {
		return NotFoundError{}
	}
	return read[T](found[0], false)!
}

// exec runs a statement that changes rows, or returns nothing.
pub fn exec(ctx context.Context, stmt string, args ...Value) !Result {
	return run_exec(ctx, stmt, args)
}

// unprepared runs several statements separated by semicolons, without
// binding values. Never put user input in it.
pub fn unprepared(ctx context.Context, stmt string) ! {
	mut s := open_session(ctx)!
	defer {
		s.close()
	}
	s.script(stmt)!
}
