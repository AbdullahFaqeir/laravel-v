module search

import context
import strconv
import time
import x.json2
import laravel.cache
import laravel.db
import laravel.event
import laravel.log
import laravel.model
import laravel.queue

// lock_ttl is how long a row's sync may hold the row's lock.
const lock_ttl = time.minute

// lock_wait is how long an inline sync waits for another sync of the row
// to finish.
const lock_wait = 10 * time.second

// listeners_of returns the listeners that sync T's index after
// model.create, model.update, model.save and model.delete commit. A
// failed sync doesn't fail the write, whose row is already saved: the
// listener reports the error, and the event's other listeners run.
fn listeners_of[T](s &Searcher, ix &Indexed) []event.Listener {
	return [
		event.listen[model.Created[T]](fn [s, ix] [T](ctx context.Context, e model.Created[T]) ! {
			if is_muted(ctx) || !s.syncs(ix) {
				return
			}
			s.written(ctx, ix, model.key_of(e.model))
		}).continue_on_error(),
		event.listen[model.Updated[T]](fn [s, ix] [T](ctx context.Context, e model.Updated[T]) ! {
			if is_muted(ctx) || !s.syncs(ix) || !changed[T](ix, e) {
				return
			}
			s.written(ctx, ix, model.key_of(e.model))
		}).continue_on_error(),
		event.listen[model.Deleted[T]](fn [s, ix] [T](ctx context.Context, e model.Deleted[T]) ! {
			if is_muted(ctx) || !s.syncs(ix) {
				return
			}
			s.written(ctx, ix, model.key_of(e.model))
		}).continue_on_error(),
	]
}

// listeners returns the listeners that sync each searchable model's
// index after its writes commit, which laravel.new registers.
pub fn (s &Searcher) listeners() []event.Listener {
	mut all := []event.Listener{}
	for ix in s.indexes {
		all << ix.model.listeners(s, ix)
	}
	return all
}

// changed reports whether the model.Updated event e changes what the
// index holds for its model.
fn changed[T](ix &Indexed, e model.Updated[T]) bool {
	$if T is ReindexChecker[T] {
		return e.model.search_needs_reindex(e)
	}
	// The columns search_indexed reads are unknown, so any update may
	// move the row in or out of the index. A document and an embedding
	// input read columns Laravel can't see either.
	if ix.model.indexed || ix.model.document != '' || ix.model.embedding_input {
		return true
	}
	for c in e.changes {
		if _ := ix.field(c.column) {
			return true
		}
	}
	return false
}

// syncs reports whether a sync of ix does anything: it doesn't on the
// discard engine, which keeps nothing, so a sync there embeds nothing,
// nor on the database engine, unless Laravel embeds the model into its
// table.
fn (s &Searcher) syncs(ix &Indexed) bool {
	if s.discards {
		return false
	}
	if s.engine == none {
		return ix.embeds()
	}
	return true
}

// written syncs the row of a model write, and reports a failure, since
// the write is saved.
fn (s &Searcher) written(ctx context.Context, ix &Indexed, key db.Value) {
	s.sync_one(ctx, ix, key) or {
		report(ctx, error('search: the write of ${ix.model.type_name} ${key_text(key)} is saved, but syncing it failed, so the index may not have it; sync the row again with search.sync, or run `search:import ${ix.model.short_name}`: ${err.msg()}'))
	}
}

// report reports err as the application ctx carries reports the errors
// that are its fault: in its log, at the error level, and to its report
// hook.
fn report(ctx context.Context, err IError) {
	log.report(ctx, log.from(ctx).in_package('laravel/search'), err, log.attr('type', err.type_name()))
}

// sync_one makes the index match the database for the row with key:
// queued and debounced with SEARCH_QUEUE, or now under the row's lock.
fn (s &Searcher) sync_one(ctx context.Context, ix &Indexed, key db.Value) ! {
	if s.cfg.queue {
		queue.dispatch(ctx, new_sync_job(ix, [key], s.cfg.debounce_for, s.cfg.max_wait))!
		return
	}
	cache.lock(ix.lock_name(key), lock_ttl).block_run(ctx, lock_wait, fn [s, ix, key] (ctx context.Context) ! {
		s.apply(ctx, ix, [key])!
	})!
}

// sync_many makes the index match the database for the rows with keys,
// at most chunk_size of them, without the rows' locks or debouncing:
// queued as one job with SEARCH_QUEUE, or now.
fn (s &Searcher) sync_many(ctx context.Context, ix &Indexed, keys []db.Value) ! {
	if !s.cfg.queue {
		s.apply(ctx, ix, keys)!
		return
	}
	queue.dispatch(ctx, new_sync_job(ix, keys, 0, 0))!
}

// lock_name names the lock that a sync of the row with key holds.
fn (ix &Indexed) lock_name(key db.Value) string {
	return 'laravel:search:${ix.name}:${key_text(key)}'
}

// apply reads the rows with keys through the model's search_indexed,
// sends the rows it finds to the engine, and removes the keys it doesn't
// find from the index. For a model that Laravel embeds, it embeds the
// rows it finds first, in batches of 100, into their documents, or on
// the database engine into the table's embedding column, which is all it
// does there.
fn (s &Searcher) apply(ctx context.Context, ix &Indexed, keys []db.Value) ! {
	if !s.syncs(ix) || keys.len == 0 {
		return
	}
	// The row was just written, so a replica may not have it yet.
	writer := db.writer(ctx)
	rows := ix.model.read(writer, ix.fields, keys)!
	mut documents := []SearchDocument{cap: rows.len}
	mut texts := []string{cap: rows.len}
	mut found := map[string]bool{}
	for row in rows {
		documents << row.document
		texts << row.text
		found[key_text(row.document.key)] = true
	}
	if ix.embeds() {
		s.embed_rows(writer, ix, texts, mut documents)!
	}
	engine := s.engine or { return }
	mut missing := []db.Value{}
	for key in keys {
		if key_text(key) !in found {
			missing << index_value(key)
		}
	}
	if documents.len > 0 {
		engine.upsert(writer, &ix.SearchIndex, documents)!
	}
	if missing.len > 0 {
		engine.delete(writer, &ix.SearchIndex, missing)!
	}
}

// each_chunk calls f with the keys that q, a query selecting the key
// column, reads, at most chunk_size at a time, in key order, and returns
// how many keys it read.
fn (ix &Indexed) each_chunk(ctx context.Context, q db.Query, f fn (keys []db.Value) !) !int {
	ordered := q.reorder().order_by(ix.key_column()).limit(chunk_size)
	mut last := db.null
	mut first := true
	mut total := 0
	for {
		mut page := ordered
		if !first {
			page = page.where(ix.key_column(), '>', last)
		}
		chunk := page.pluck[db.Value](ctx, ix.key.column)!
		if chunk.len == 0 {
			return total
		}
		total += chunk.len
		f(chunk)!
		if chunk.len < chunk_size {
			return total
		}
		last = chunk.last()
		first = false
	}
	return total
}

// sync makes the index match the database for the rows of models. Use it
// after writes that dispatch no model events, such as a query's update
// or insert, and after a query's delete, with the deleted models, or
// models holding only their keys:
//
//	search.sync(ctx, [models.Post{id: 42}, models.Post{id: 43}])!
//
// sync reads each row through the model's search_indexed when it runs,
// so it sends the rows search_indexed returns and removes the others from
// the index. It handles 500 rows at a time, and with SEARCH_QUEUE it
// queues a job for each 500 rows instead. For a model that Laravel
// embeds, sync embeds the rows again, and on the database engine stores
// their embeddings, which is all it does there. On the database engine,
// sync does nothing for other models, because it keeps no index.
//
// sync panics if ctx carries no application, and returns an error when T
// isn't a searchable model.
pub fn sync[T](ctx context.Context, models []T) ! {
	s := from(ctx, 'search.sync')
	ix := s.index_of(typeof[T]().name)!
	if !s.syncs(ix) {
		return
	}
	s.sync_keys(ctx, ix, models.map(model.key_of(it)))!
}

// sync_query makes the index match the database for the rows a model
// query reads, 500 at a time, as sync does:
//
//	search.sync_query(ctx, model.query[models.Post]().where_eq('user_id', user.id))!
//
// A query reads only the rows that still exist, so after a query's
// delete, pass the deleted models to sync.
pub fn sync_query[T](ctx context.Context, q model.Builder[T]) ! {
	s := from(ctx, 'search.sync_query')
	ix := s.index_of(typeof[T]().name)!
	if !s.syncs(ix) {
		return
	}
	ix.each_chunk(ctx, q.select(['id']), fn [s, ix, ctx] (keys []db.Value) ! {
		s.sync_many(ctx, ix, keys)!
	})!
}

// sync_keys syncs the rows with keys: one row as a model write's sync,
// and more 500 at a time.
fn (s &Searcher) sync_keys(ctx context.Context, ix &Indexed, keys []db.Value) ! {
	if keys.len == 1 {
		s.sync_one(ctx, ix, keys[0])!
		return
	}
	for start := 0; start < keys.len; start += chunk_size {
		end := if start + chunk_size < keys.len { start + chunk_size } else { keys.len }
		s.sync_many(ctx, ix, keys[start..end])!
	}
}

// SearchSync is the job that syncs an index with the rows of keys. A job
// with one key is a model write's sync, debounced and locked by its row.
// A job with more is a chunk of a bulk sync. Each key is the JSON of the
// key, as the Go port's job holds it, such as 42 or "0193b000-...".
pub struct SearchSync {
pub:
	model string
	// index is the model's index, with the application's prefix, which
	// keeps two applications' syncs of a row from replacing each other.
	index string
	keys  []string
	// debounce_for and max_wait, in nanoseconds, debounce a model write's
	// sync.
	debounce_for i64
	max_wait     i64
}

// sync_options are a queued sync's options: 10 tries, waiting 1 second,
// 5 seconds, and then 30 seconds before each retry, so a sync outlasts
// an engine that's down for a moment.
const sync_options = queue.Options{
	tries:   10
	backoff: [time.second, 5 * time.second, 30 * time.second]
}

fn new_sync_job(ix &Indexed, keys []db.Value, debounce_for time.Duration, max_wait time.Duration) SearchSync {
	return SearchSync{
		model:        ix.model.type_name
		index:        ix.name
		keys:         keys.map(key_json(it))
		debounce_for: i64(debounce_for)
		max_wait:     i64(max_wait)
	}
}

// key_json returns a key as JSON: a number, or a string in quotes.
fn key_json(key db.Value) string {
	value := index_value(key)
	return match value {
		string { json2.encode(value) }
		else { key_text(value) }
	}
}

pub fn (j SearchSync) job_name() string {
	return 'laravel.search.sync'
}

pub fn (j SearchSync) job_options() queue.Options {
	return queue.Options{
		...sync_options
		debounce_for: time.Duration(j.debounce_for)
		max_wait:     time.Duration(j.max_wait)
	}
}

// debounce_id debounces a model write's sync by its index and key, as
// the row's lock is named. Only a write's sync, which has one key, sets
// debounce_for.
pub fn (j SearchSync) debounce_id() string {
	return j.index + ':' + j.keys.join(',')
}

pub fn (j SearchSync) handle(ctx context.Context) ! {
	s := from(ctx, 'search.sync')
	ix := s.lookup(j.model) or { return queue.fail(err) }
	mut keys := []db.Value{cap: j.keys.len}
	for raw in j.keys {
		keys << ix.parse_key_json(raw) or {
			return queue.fail(error('search: the key ${raw} of ${ix.model.type_name} couldn\'t be decoded: ${err.msg()}'))
		}
	}
	if keys.len != 1 {
		s.apply(ctx, ix, keys) or { return syncing(ix, keys, err) }
		return
	}
	// Another worker syncs the row, so this job tries again once it's
	// done, and reads the row as that sync left it.
	ran := cache.lock(ix.lock_name(keys[0]), lock_ttl).run(ctx, fn [s, ix, keys] (ctx context.Context) ! {
		s.apply(ctx, ix, keys) or { return syncing(ix, keys, err) }
	})!
	if !ran {
		return queue.release(time.second)
	}
}

// parse_key_json reads a key a sync job holds as the model's key type
// holds it.
fn (ix &Indexed) parse_key_json(raw string) !db.Value {
	if ix.key.kind == .text {
		decoded := json2.decode[string](raw)!
		return db.Value(decoded)
	}
	return ix.parse_key(raw)
}

// parse_key reads a key an engine found, as text, as the model's key
// type holds it.
fn (ix &Indexed) parse_key(text string) !db.Value {
	return match ix.key.kind {
		.text {
			db.Value(text)
		}
		.integer {
			if ix.key.unsigned {
				db.Value(strconv.parse_uint(text, 10, 64)!)
			} else {
				db.Value(strconv.parse_int(text, 10, 64)!)
			}
		}
		else {
			return error("it isn't a whole number or text")
		}
	}
}

// syncing names the model and the keys of a queued sync that failed with
// err, so the failed job says which rows the index may lack.
fn syncing(ix &Indexed, keys []db.Value, err IError) IError {
	if keys.len == 1 {
		return error('search: syncing ${ix.model.type_name} ${key_text(keys[0])}: ${err.msg()}')
	}
	listed := keys[..if keys.len < 3 { keys.len } else { 3 }].map(key_text(it))
	more := if keys.len > listed.len { ', and ${keys.len - listed.len} more' } else { '' }
	return error('search: syncing ${keys.len} ${ix.model.type_name} rows, with the keys ${listed.join(', ')}${more}: ${err.msg()}')
}

// sync_job returns the job that a write of the row of the model named
// model with key queues, and the name of the row's lock, for a test
// that dispatches or locks it itself.
pub fn sync_job(ctx context.Context, model_name string, key db.Value) !(SearchSync, string) {
	s := from(ctx, 'search.sync_job')
	ix := s.lookup(model_name)!
	return new_sync_job(ix, [key], s.cfg.debounce_for, s.cfg.max_wait), ix.lock_name(key)
}
