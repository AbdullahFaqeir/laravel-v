module db

import context

// RowPages reads a query's rows a page at a time, each page with a query
// of its own. Pages and Lazy read a type from it; a caller that builds
// its own values from rows, as models do, reads it directly.
pub struct RowPages {
mut:
	ctx       context.Context
	query     Query
	key       string // the column pages are read by, as the caller named it
	column    string // the same column, named by its table when the query joins
	desc      bool
	size      int
	remaining int = -1 // how many rows the query's limit still allows, or -1
	offset    int
	last      Value = Value(Null{})
	started   bool
	done      bool
	problem   string
}

// next returns the next page of rows, or no rows once every page has
// been read.
pub fn (mut p RowPages) next() ![]Row {
	if p.done {
		return []Row{}
	}
	if p.problem != '' {
		p.done = true
		return error(p.problem)
	}
	n := if p.remaining >= 0 && p.remaining < p.size { p.remaining } else { p.size }
	if n <= 0 {
		p.done = true
		return []Row{}
	}
	mut page := p.query.fork()
	if p.column != '' {
		page.orders = []Order{}
		page = page.limit(n).ordered(Order{
			column: p.column
			desc:   p.desc
		})
		if p.started {
			page = page.offset(0).where(p.column, if p.desc { '<' } else { '>' }, p.last)
		}
		page.keys = [p.column]
	} else {
		page = page.offset(p.offset).limit(n)
	}
	found := page.fetch(p.ctx) or {
		p.done = true
		return err
	}
	if found.len == 0 {
		p.done = true
		return []Row{}
	}
	if found.len < n {
		p.done = true
	}
	if p.remaining >= 0 {
		p.remaining -= n
	}
	if p.column == '' {
		p.offset += n
		return found
	}
	key := found[found.len - 1].get(key_name(0)) or { Value(Null{}) }
	if key is Null {
		p.done = true
		return error("db: chunk_by_id pages by ${p.key}, but a row holds NULL in it: page by a column that can't be NULL")
	}
	p.last = key
	p.started = true
	// The key was read under a name of its own, after the query's columns.
	mut out := []Row{cap: found.len}
	for row in found {
		out << Row{
			columns: row.columns[..row.columns.len - 1]
			values:  row.values[..row.values.len - 1]
			ctx:     row.ctx
		}
	}
	return out
}

// row_pages_by_id reads the query's rows in pages ordered by a key
// column: see chunk_by_id.
pub fn (q Query) row_pages_by_id(ctx context.Context, size int, key string, desc bool) RowPages {
	return RowPages{
		ctx:       ctx
		query:     q.grouped()
		key:       key
		column:    q.qualify(key)
		desc:      desc
		size:      size
		remaining: q.max_rows
	}
}

// row_pages reads the query's rows in pages by limit and offset: see chunk.
pub fn (q Query) row_pages(ctx context.Context, size int) RowPages {
	mut problem := ''
	if q.orders.len == 0 {
		problem = "db: chunk needs an order, so the pages don't overlap: add order_by, or use chunk_by_id"
	} else if size < 1 {
		problem = 'db: chunk needs a size of at least 1, but it was given ${size}'
	}
	return RowPages{
		ctx:       ctx
		query:     q
		size:      size
		remaining: q.max_rows
		offset:    q.skip
		problem:   problem
	}
}

// Pages reads a query's rows a page at a time: see chunk_by_id.
pub struct Pages[T] {
mut:
	rows   RowPages
	source Source
}

// next returns the next page, or an empty list once every page has been
// read.
pub fn (mut p Pages[T]) next() ![]T {
	return read_all[T](p.rows.next()!, p.source)
}

// Lazy reads a query's rows one at a time, a page behind the scenes: see
// lazy_by_id.
pub struct Lazy[T] {
mut:
	rows   RowPages
	source Source
	page   []Row
	at     int
pub mut:
	// row is the row that the last call of next read.
	row T
}

// next reads the next row into row, and reports whether there was one.
pub fn (mut l Lazy[T]) next() !bool {
	if l.at >= l.page.len {
		l.page = l.rows.next()!
		l.at = 0
		if l.page.len == 0 {
			return false
		}
	}
	l.row = read[T](l.page[l.at], l.source)!
	l.at++
	return true
}

// chunk_by_id reads the rows in pages of a size, ordered by an integer
// key column. Each page starts after the last key of the page before, so
// the loop may update or delete the rows it reads, and a page costs the
// same however far into the table it is.
//
//	mut pages := db.table('users').where_eq('active', false).chunk_by_id[User](r, 100, 'id')
//	for {
//		users := pages.next()!
//		if users.len == 0 {
//			break
//		}
//		db.table('users').where_in('id', users.map(it.id)).update(r, {'archived': true})!
//	}
//
// The query's limit caps the rows read in all, and its order is replaced
// by the key's.
pub fn (q Query) chunk_by_id[T](ctx context.Context, size int, key string) Pages[T] {
	return Pages[T]{
		rows:   q.row_pages_by_id(ctx, size, key, false)
		source: q.origin()
	}
}

// chunk_by_id_desc reads pages like chunk_by_id, from the largest key down.
pub fn (q Query) chunk_by_id_desc[T](ctx context.Context, size int, key string) Pages[T] {
	return Pages[T]{
		rows:   q.row_pages_by_id(ctx, size, key, true)
		source: q.origin()
	}
}

// lazy_by_id reads the rows one at a time, while it queries a page of a
// size at a time as chunk_by_id does:
//
//	mut users := db.table('users').lazy_by_id[User](r, 500, 'id')
//	for users.next()! {
//		println(users.row.email)
//	}
pub fn (q Query) lazy_by_id[T](ctx context.Context, size int, key string) Lazy[T] {
	return Lazy[T]{
		rows:   q.row_pages_by_id(ctx, size, key, false)
		source: q.origin()
	}
}

// lazy_by_id_desc reads rows like lazy_by_id, from the largest key down.
pub fn (q Query) lazy_by_id_desc[T](ctx context.Context, size int, key string) Lazy[T] {
	return Lazy[T]{
		rows:   q.row_pages_by_id(ctx, size, key, true)
		source: q.origin()
	}
}

// chunk reads the rows in pages of a size by limit and offset, in the
// query's order, which it must have. Use it only when the loop doesn't
// change which rows match: a row that leaves the result moves the rows
// after it onto a page already read. chunk_by_id has no such limit.
pub fn (q Query) chunk[T](ctx context.Context, size int) Pages[T] {
	return Pages[T]{
		rows:   q.row_pages(ctx, size)
		source: q.origin()
	}
}

// Cursor reads the rows of one query one at a time, as the database sends
// them: see cursor. It holds a connection, and in a transaction the
// transaction's turn, until its last row is read or it is closed, so
// close a cursor that a loop leaves early.
pub struct Cursor[T] {
mut:
	stream &Stream = unsafe { nil }
	source Source
pub mut:
	// row is the row that the last call of next read.
	row T
}

// next reads the next row into row, and reports whether there was one.
pub fn (mut c Cursor[T]) next() !bool {
	if c.stream == unsafe { nil } || !c.stream.next()! {
		return false
	}
	c.row = read[T](c.stream.row(), c.source) or {
		c.close()
		return err
	}
	return true
}

// close ends the cursor before its last row.
pub fn (mut c Cursor[T]) close() {
	if c.stream != unsafe { nil } {
		c.stream.close()
	}
}

// cursor runs the query once and reads its rows one at a time, building
// each value only when the loop reaches it:
//
//	mut users := db.table('users').order_by('id').cursor[User](r)!
//	for users.next()! {
//		println(users.row.email)
//	}
pub fn (q Query) cursor[T](ctx context.Context) !Cursor[T] {
	scoped := q.scoped(ctx)
	stmt, args := q.select_sql(dialect_of(scoped)!)!
	return Cursor[T]{
		stream: run_stream(scoped, stmt, args)!
		source: q.origin()
	}
}

// cursor runs a query written in SQL once and reads its rows one at a
// time, building each value only when the loop reaches it:
//
//	mut posts := db.cursor[Post](r, 'select * from posts where votes > ? order by votes desc', 10)!
//	for posts.next()! {
//		println(posts.row.title)
//	}
pub fn cursor[T](ctx context.Context, stmt string, args ...Value) !Cursor[T] {
	return Cursor[T]{
		stream: run_stream(ctx, stmt, args)!
	}
}
