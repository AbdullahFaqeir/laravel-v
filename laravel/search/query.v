module search

import context
import laravel.db
import laravel.jinja
import laravel.model
import laravel.pagination

// SearchBuilder builds a search of models of type T. Like model.Builder,
// every method returns a new SearchBuilder without changing the receiver.
// Start one with query.
//
// Filters and orders name a column of T. A search may filter by the
// model's key and by fields marked filterable, and sort by the key and
// by fields marked sortable. A filter or an order on another column makes
// the terminal return an error that names the option to add, so a search
// that works on the database engine works on the engines that keep an
// index. Matches that tie on every order are sorted by key, newest first.
pub struct SearchBuilder[T] {
	terms   string
	filters []SearchFilter
	orders  []SearchOrder
	// limit is the limit that limit set, which limited reports.
	limit   int
	limited bool
	with    []string
	options map[string]jinja.Value
	// mode is how the search ranks, and min_similarity and weights tune
	// a semantic or hybrid search, when they're set.
	mode           Ranking
	min_similarity f64
	has_similarity bool
	text_weight    f64
	semantic_weight f64
	has_weights    bool
}

// query starts a search of T's models for terms, which get, paginate and
// the other terminals run:
//
//	posts := search.query[models.Post](r.query('q')).where_eq('published', true).paginate(r, r.page(15))!
//
// Empty or blank terms match every model that search_indexed keeps and
// that passes the filters, so a search box that's empty lists the
// models. The terms match as typed, so the % and _ in snake_case or 100%
// don't match other characters.
pub fn query[T](terms string) SearchBuilder[T] {
	return SearchBuilder[T]{
		terms: terms
	}
}

// filtered_by returns a new builder with the filter f.
fn (b SearchBuilder[T]) filtered_by(f SearchFilter) SearchBuilder[T] {
	mut filters := b.filters.clone()
	filters << f
	return SearchBuilder[T]{
		...b
		filters: filters
	}
}

// where_eq keeps the models whose column equals value.
pub fn (b SearchBuilder[T]) where_eq(column string, value db.Value) SearchBuilder[T] {
	return b.filtered_by(SearchFilter{ column: column, op: .equal, value: value })
}

// where_ne keeps the models whose column doesn't equal value.
pub fn (b SearchBuilder[T]) where_ne(column string, value db.Value) SearchBuilder[T] {
	return b.filtered_by(SearchFilter{ column: column, op: .not_equal, value: value })
}

// where_lt keeps the models whose column is less than value.
pub fn (b SearchBuilder[T]) where_lt(column string, value db.Value) SearchBuilder[T] {
	return b.filtered_by(SearchFilter{ column: column, op: .less, value: value })
}

// where_le keeps the models whose column is at most value.
pub fn (b SearchBuilder[T]) where_le(column string, value db.Value) SearchBuilder[T] {
	return b.filtered_by(SearchFilter{ column: column, op: .less_or_equal, value: value })
}

// where_gt keeps the models whose column is greater than value.
pub fn (b SearchBuilder[T]) where_gt(column string, value db.Value) SearchBuilder[T] {
	return b.filtered_by(SearchFilter{ column: column, op: .greater, value: value })
}

// where_ge keeps the models whose column is at least value.
pub fn (b SearchBuilder[T]) where_ge(column string, value db.Value) SearchBuilder[T] {
	return b.filtered_by(SearchFilter{ column: column, op: .greater_or_equal, value: value })
}

// where_in keeps the models whose column equals one of values.
pub fn (b SearchBuilder[T]) where_in(column string, values []db.Value) SearchBuilder[T] {
	return b.filtered_by(SearchFilter{ column: column, op: .in_list, values: values.clone() })
}

// where_not_in keeps the models whose column equals none of values.
pub fn (b SearchBuilder[T]) where_not_in(column string, values []db.Value) SearchBuilder[T] {
	return b.filtered_by(SearchFilter{ column: column, op: .not_in_list, values: values.clone() })
}

// when applies apply to the builder if condition is true, and returns b
// unchanged otherwise, for filters that depend on the request:
//
//	search.query[models.Post](q).when(category != '', fn [category] (b search.SearchBuilder[models.Post]) search.SearchBuilder[models.Post] {
//		return b.where_eq('category', category)
//	}).get(r)!
pub fn (b SearchBuilder[T]) when(condition bool, apply fn (SearchBuilder[T]) SearchBuilder[T]) SearchBuilder[T] {
	if !condition {
		return b
	}
	return apply(b)
}

fn (b SearchBuilder[T]) ordered(column string, desc bool) SearchBuilder[T] {
	mut orders := b.orders.clone()
	orders << SearchOrder{
		column: column
		desc:   desc
	}
	return SearchBuilder[T]{
		...b
		orders: orders
	}
}

// order_by sorts the models by column in ascending order, in place of
// relevance. Later orders break ties in earlier ones.
pub fn (b SearchBuilder[T]) order_by(column string) SearchBuilder[T] {
	return b.ordered(column, false)
}

// order_by_desc sorts the models by column in descending order.
pub fn (b SearchBuilder[T]) order_by_desc(column string) SearchBuilder[T] {
	return b.ordered(column, true)
}

// latest sorts the models by column in descending order, newest first.
pub fn (b SearchBuilder[T]) latest(column string) SearchBuilder[T] {
	return b.ordered(column, true)
}

// oldest sorts the models by column in ascending order, oldest first.
pub fn (b SearchBuilder[T]) oldest(column string) SearchBuilder[T] {
	return b.ordered(column, false)
}

// limit keeps at most n models, which is positive, in get and keys. The
// paginators read one page instead.
pub fn (b SearchBuilder[T]) limit(n int) SearchBuilder[T] {
	return SearchBuilder[T]{
		...b
		limit:   n
		limited: true
	}
}

// with eager-loads relationships of the models a search returns, as
// model.Builder.with does, such as with(['user', 'comments.user']).
pub fn (b SearchBuilder[T]) with(relations []string) SearchBuilder[T] {
	mut with := b.with.clone()
	with << relations
	return SearchBuilder[T]{
		...b
		with: with
	}
}

// options merges parameters of the engine's own into the request the
// search sends it, such as Meilisearch's facets, and returns a new
// builder. They replace Laravel's parameters of the same name. On the
// database engine, which runs a query rather than sending a request, the
// search returns an error:
//
//	raw := search.query[models.Post](q).options({'facets': jsontext.value(['user_id'])}).raw(r)!
pub fn (b SearchBuilder[T]) options(options map[string]jinja.Value) SearchBuilder[T] {
	mut merged := b.options.clone()
	for k, v in options {
		merged[k] = v
	}
	return SearchBuilder[T]{
		...b
		options: merged
	}
}

// get runs the search and returns the matching models, best match
// first, or in the order of order_by. When nothing matches, it returns
// an empty list. Without limit, the database engine returns every
// match, and an engine that keeps an index returns the first 1,000.
pub fn (b SearchBuilder[T]) get(ctx context.Context) ![]T {
	s, ix, vector := b.prepare(ctx)!
	if s.engine == none && b.mode == .text {
		mut q := b.database(ctx, ix)!
		if b.limit > 0 {
			q = q.limit(b.limit)
		}
		return q.get(ctx)
	}
	keys, _ := b.found(ctx, s, ix, vector, 0, b.limit, false)!
	return b.load(ctx, ix, keys)
}

// raw runs the search and returns the engine's response, decoded from
// JSON, such as the facets Meilisearch counts with options:
//
//	raw := search.query[models.Post](q).options({'facets': jsontext.value(['user_id'])}).raw(r)!
//
// A text, semantic or hybrid search returns the engine's one answer.
// The database engine has no response of its own, so on it raw returns
// an error.
pub fn (b SearchBuilder[T]) raw(ctx context.Context) !jinja.Value {
	s, ix, vector := b.prepare(ctx)!
	engine := s.engine or {
		return error("search: the `database` engine runs `search.query[${ix.model.type_name}]` as a query of the model's table, so it has no raw response; use get, or set SEARCH_ENGINE to an engine that keeps an index")
	}
	hits := engine.search(ctx, &ix.SearchIndex, b.request(0, b.limit, false, vector))!
	return hits.raw
}

// first runs the search and returns the best match. When nothing
// matches, it returns a db.NotFoundError, which maps to HTTP 404.
pub fn (b SearchBuilder[T]) first(ctx context.Context) !T {
	models := b.limit(1).get(ctx)!
	if models.len == 0 {
		return db.NotFoundError{
			table: model.table_of[T]()
		}
	}
	return models[0]
}

// keys runs the search and returns the keys of the matching models,
// without loading the models.
pub fn (b SearchBuilder[T]) keys(ctx context.Context) ![]db.Value {
	s, ix, vector := b.prepare(ctx)!
	keys, _ := b.found(ctx, s, ix, vector, 0, b.limit, false)!
	return keys
}

// paginate runs the search and returns one page of the matching models
// with the number that match in all. The page links keep the request's
// query string, so the next page searches for the same terms:
//
//	posts := search.query[models.Post](r.query('q')).paginate(r, r.page(15))!
pub fn (b SearchBuilder[T]) paginate(ctx context.Context, page pagination.Page) !pagination.Paginator[T] {
	s, ix, vector := b.prepare(ctx)!
	if s.engine == none && b.mode == .text {
		return b.database(ctx, ix)!.paginate(ctx, page)!.with_query_string()
	}
	size := if page.size < 1 { 1 } else { page.size }
	keys, total := b.found(ctx, s, ix, vector, int(page.offset()), size, true)!
	models := b.load(ctx, ix, keys)!
	return pagination.new(models, total, page).with_query_string()
}

// simple_paginate runs the search and returns one page of the matching
// models, reading one more model instead of counting them to tell
// whether another page follows. The page links keep the request's query
// string.
pub fn (b SearchBuilder[T]) simple_paginate(ctx context.Context, page pagination.Page) !pagination.SimplePaginator[T] {
	s, ix, vector := b.prepare(ctx)!
	if s.engine == none && b.mode == .text {
		return b.database(ctx, ix)!.simple_paginate(ctx, page)!.with_query_string()
	}
	size := if page.size < 1 { 1 } else { page.size }
	keys, _ := b.found(ctx, s, ix, vector, int(page.offset()), size + 1, false)!
	models := b.load(ctx, ix, keys)!
	return pagination.simple(models, page).with_query_string()
}

// prepare checks the search's terms, filters and orders, and returns the
// application's searcher, T's index, and the terms' embedding, as vector
// returns it.
fn (b SearchBuilder[T]) prepare(ctx context.Context) !(&Searcher, &Indexed, []f32) {
	s := from(ctx, 'search.query')
	ix := s.index_of(typeof[T]().name)!
	mut problems := []string{}
	if b.limited && b.limit < 1 {
		problems << 'search: limit takes a positive number of models, but the search of `${ix.model.type_name}` passed ${b.limit}; pass at least 1, or remove limit'
	}
	for f in b.filters {
		if problem := ix.check(f.column, 'filter', 'filterable') {
			problems << problem
		}
	}
	for o in b.orders {
		if problem := ix.check(o.column, 'sort', 'sortable') {
			problems << problem
		}
	}
	dialect := db.dialect_of(ctx)!
	problems << b.check_mode(s, ix, dialect)
	if s.engine == none && b.options.len > 0 {
		problems << "search: the `database` engine runs `search.query[${ix.model.type_name}]` as a query of the model's table, so it has no request for options; use the where methods and limit, or set SEARCH_ENGINE to an engine that keeps an index"
	}
	if s.engine == none && ix.model.document != '' {
		for f in b.filters {
			if problem := ix.check_column(f.column) {
				problems << problem
			}
		}
		for o in b.orders {
			if problem := ix.check_column(o.column) {
				problems << problem
			}
		}
		if !ix.text().any(ix.columns[it.column]) {
			problems << "search: the `database` engine searches `${ix.model.type_name}`'s table, which has none of the text fields of `${ix.model.document}`; mark a field that's also a column of `${ix.model.type_name}`, or set SEARCH_ENGINE to an engine that keeps an index"
		}
	}
	if problems.len > 0 {
		return error(problems.join('\n'))
	}
	vector := b.vector(ctx, s, ix)!
	return s, ix, vector
}

// check_column returns a problem unless the database engine can filter
// or sort by column, which a document struct's field names: unless the
// model has the column.
fn (ix &Indexed) check_column(column string) ?string {
	if ix.columns[column] {
		return none
	}
	field := ix.struct_field(column) or { '' }
	return "search: the `database` engine searches `${ix.model.type_name}`'s table, which has no column `${column}` for `${ix.model.document}`'s `${field}` field; filter and sort by fields that are columns of `${ix.model.type_name}`, or set SEARCH_ENGINE to an engine that keeps an index"
}

// check returns a problem unless a search may filter or sort on column,
// where action is filter or sort, and option is the option that allows
// it.
fn (ix &Indexed) check(column string, action string, option string) ?string {
	if column == ix.key.column {
		return none
	}
	if f := ix.field(column) {
		if (option == 'filterable' && f.filter) || (option == 'sortable' && f.sort) {
			return none
		}
	}
	if field := ix.struct_field(column) {
		return "search: a search of `${ix.model.type_name}` can't ${action} on `${column}`, which isn't marked `${option}`; add `${option}` to the search attribute of `${ix.model.tagged}`'s `${field}` field"
	}
	if ix.model.document != '' {
		return "search: `${ix.model.document}` has no field for `${column}`; `${ix.model.type_name}`'s search_document returns a `${ix.model.document}`, whose fields replace the model's in the index, so add the field to `${ix.model.document}`, marked @[laravel.search.Field('${option}')]"
	}
	return 'search: `${ix.model.tagged}` has no column `${column}`'
}

// database returns the database engine's search: a model query of the
// rows search_indexed keeps whose text fields match the terms, with the
// search's filters and orders, or relevance without any, and then the
// key, newest first.
fn (b SearchBuilder[T]) database(ctx context.Context, ix &Indexed) !model.Builder[T] {
	dialect := db.dialect_of(ctx)!
	mut q := b.filtered(ix)
	blank := b.terms.trim_space() == ''
	if !blank {
		terms := b.terms
		q = q.where_group(fn [ix, terms, dialect] [T](q model.Builder[T]) model.Builder[T] {
			return matching[T](q, ix, terms, dialect)
		})
	}
	columns := ix.full_text()
	if !blank && b.orders.len == 0 && columns.len > 0 && dialect != .sqlite {
		q = q.order_by_relevance(db.FullText{
			columns: columns
			terms:   b.terms
		})
	}
	for o in b.orders {
		q = if o.desc { q.order_by_desc(o.column) } else { q.order_by(o.column) }
	}
	// Matches that tie stay on the same page from one request to the
	// next.
	q = q.order_by_desc(ix.key.column)
	if b.with.len > 0 {
		q = q.with(b.with)
	}
	return q
}

// filtered returns a model query of the rows search_indexed keeps that
// pass the search's filters, which prepare checked. Each filter's value
// goes to the query as given, so a comparison with null is IS NULL, as in
// a model query.
fn (b SearchBuilder[T]) filtered(ix &Indexed) model.Builder[T] {
	mut q := indexed_query[T]()
	for f in b.filters {
		column := ix.model.table + '.' + f.column
		q = match f.op {
			.in_list { q.where_in(column, f.values) }
			.not_in_list { q.where_not_in(column, f.values) }
			else { q.where(column, f.op.str(), f.value) }
		}
	}
	return q
}

// matching returns q with the condition that one of the text fields
// matches the terms as a whole, as Scout's database engine matches them:
// like '%terms%' for text, like 'terms%' for prefix, and a full-text
// search of the fulltext fields together, which SQLite matches with like
// instead. The terms' %, _ and \ match as typed.
fn matching[T](q model.Builder[T], ix &Indexed, terms string, dialect db.Dialect) model.Builder[T] {
	escaped := escape_like(terms)
	mut out := q
	mut full_text := []string{}
	for f in ix.fields {
		if f.matching == .no_match || !ix.columns[f.column] {
			continue
		}
		if f.matching == .full_text && dialect != .sqlite {
			full_text << f.column
		} else if f.matching == .prefix {
			out = out.or_where_raw(like(dialect, ix.model.table + '.' + f.column), [
				db.Value(escaped + '%'),
				like_escape,
			])
		} else {
			out = out.or_where_raw(like(dialect, ix.model.table + '.' + f.column), [
				db.Value('%' + escaped + '%'),
				like_escape,
			])
		}
	}
	if full_text.len > 0 {
		out = out.or_where_group(fn [full_text, terms] [T](q model.Builder[T]) model.Builder[T] {
			return q.where_full_text(db.FullText{
				columns: full_text
				terms:   terms
			})
		})
	}
	return out
}

// like_escape is the escape character of the like patterns that matching
// builds, on every database.
const like_escape = '\\'

// escape_like escapes the characters a like pattern gives a meaning to.
fn escape_like(terms string) string {
	mut out := []u8{cap: terms.len}
	for c in terms {
		if c == `\\` || c == `%` || c == `_` {
			out << `\\`
		}
		out << c
	}
	return out.bytestr()
}

// like returns a condition that column matches a pattern, ignoring case,
// with the pattern and the escape character as its arguments.
fn like(dialect db.Dialect, column string) string {
	quoted := db.quote(dialect, column)
	return match dialect {
		.postgres { quoted + ' ilike ? escape ?' }
		.mysql, .mariadb { 'lower(' + quoted + ') like lower(?) escape ?' }
		else { quoted + ' like ? escape ?' }
	}
}

// full_text returns the columns of the fields marked fulltext.
fn (ix &Indexed) full_text() []string {
	mut columns := []string{}
	for f in ix.fields {
		if f.matching == .full_text && ix.columns[f.column] {
			columns << f.column
		}
	}
	return columns
}

// max_hits is how many matches get and keys return without a limit, on
// an engine that keeps an index.
const max_hits = 1000

// request returns what the search asks an engine for the matches from
// offset, at most limit of them, or max_hits without a limit. count asks
// for the number that match in all, and vector is the terms' embedding
// for a semantic or hybrid search.
fn (b SearchBuilder[T]) request(offset int, limit int, count bool, vector []f32) SearchRequest {
	terms := if b.terms.trim_space() == '' { '' } else { b.terms }
	text_weight, semantic_weight := b.weighed()
	similarity := if b.mode != .text && b.has_similarity { ?f64(b.min_similarity) } else { none }
	return SearchRequest{
		terms:           terms
		mode:            b.mode
		vector:          vector
		min_similarity:  similarity
		text_weight:     if b.mode == .hybrid { text_weight } else { 0 }
		semantic_weight: if b.mode == .hybrid { semantic_weight } else { 0 }
		filters:         b.filters.map(indexed(it))
		orders:          b.orders.clone()
		offset:          offset
		limit:           if limit <= 0 { max_hits } else { limit }
		count:           count
		options:         b.options.clone()
	}
}

// found returns the keys of the matches from offset, at most limit of
// them, best match first, and with count, the number that match in all.
// Without a limit, the database engine returns every match, and an
// engine that keeps an index the first max_hits. On the database engine,
// a hybrid search has the matches it fused.
fn (b SearchBuilder[T]) found(ctx context.Context, s &Searcher, ix &Indexed, vector []f32, offset int, limit int, count bool) !([]db.Value, i64) {
	if engine := s.engine {
		hits := engine.search(ctx, &ix.SearchIndex, b.request(offset, limit, count, vector))!
		mut keys := []db.Value{cap: hits.keys.len}
		for text in hits.keys {
			keys << ix.parse_key(text) or {
				return error("search: the engine found the key \"${text}\" in index ${ix.name}, which isn't a key of ${ix.model.type_name}: ${err.msg()}")
			}
		}
		return keys, i64(hits.total)
	}
	if b.mode == .hybrid {
		keys := b.hybrid_keys(ctx, ix, vector)!
		from := if offset < keys.len { offset } else { keys.len }
		mut to := keys.len
		if limit > 0 && from + limit < to {
			to = from + limit
		}
		return keys[from..to], i64(keys.len)
	}
	mut q := if b.mode == .semantic {
		b.semantic_query(ix, vector)
	} else {
		b.database(ctx, ix)!.select([ix.key.column])
	}
	mut total := i64(0)
	if count {
		total = q.count(ctx)!
	}
	if limit > 0 {
		q = q.limit(limit)
	}
	keys := q.offset(offset).pluck[db.Value](ctx, ix.key.column)!
	return keys, total
}

// load returns the models with keys in their order, through
// search_indexed and with, leaving out the keys whose rows are gone,
// which an index that's behind the database still holds.
fn (b SearchBuilder[T]) load(ctx context.Context, ix &Indexed, keys []db.Value) ![]T {
	if keys.len == 0 {
		return []T{}
	}
	mut q := indexed_query[T]().where_in(ix.key_column(), keys)
	if b.with.len > 0 {
		q = q.with(b.with)
	}
	found := q.get(ctx)!
	mut by_key := map[string]int{}
	for i, m in found {
		by_key[key_text(model.key_of(m))] = i
	}
	mut models := []T{cap: keys.len}
	for key in keys {
		if i := by_key[key_text(key)] {
			models << found[i]
		}
	}
	return models
}
