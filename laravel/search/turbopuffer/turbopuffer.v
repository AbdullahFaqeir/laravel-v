// Module turbopuffer provides the turbopuffer search.Engine, which keeps
// each searchable model's documents in a Turbopuffer namespace.
//
// SEARCH_ENGINE=turbopuffer selects it, and it reads TURBOPUFFER_API_KEY
// and TURBOPUFFER_REGION, which defaults to gcp-us-central1:
//
//	SEARCH_ENGINE=turbopuffer
//	TURBOPUFFER_API_KEY=tpuf_...
//	TURBOPUFFER_REGION=gcp-us-central1
//
// The engine sends each namespace's schema with every write: full-text
// search for each text field, which searches rank by BM25 with the fields'
// weights. A search matches its last word as the start of a longer word,
// as a reader types, and matches the other words whole, without typos. The
// first write creates a missing namespace. Turbopuffer ranks a query by
// its text or by one attribute, not both, so a search with terms and an
// order fails on it, and a search without terms orders by at most one
// attribute.
//
// A model that Laravel embeds gets a vector attribute called embedding,
// with an ANN index, and the namespace compares vectors by cosine
// distance. A semantic search ranks by the nearest neighbors to the terms'
// embedding, and a hybrid search sends a BM25 query and that
// nearest-neighbor query in one multi-query, which Turbopuffer fuses by
// reciprocal rank fusion with the search's weights. Turbopuffer has no
// similarity threshold, so a search with min_similarity returns an error.
// Every row of a namespace with a vector attribute needs a vector, so a
// row without text to embed gets a zero vector, which semantic searches
// rank last. For a model that Laravel doesn't embed,
// TURBOPUFFER_EMBEDDING_MODEL names a model that Turbopuffer embeds the
// text fields and the terms with, in an attribute called embedding_input.
//
// Options merge into each query, and into each query of a hybrid search,
// replacing Laravel's parameters of the same name.
//
// The engine sends its requests through module httpclient, so
// httpclienttest records them in tests.
module turbopuffer

import context
import laravel.config
import laravel.db
import laravel.httpclient
import laravel.jinja
import laravel.search

// max_window is the most rows a Turbopuffer query returns, so a search's
// matches past it are out of reach.
const max_window = 10000

// native_input is the attribute that holds the text Turbopuffer embeds
// with TURBOPUFFER_EMBEDDING_MODEL.
const native_input = 'embedding_input'

// prefix is the option of a BM25 ranking or a token filter that matches
// its last word as the start of a longer word.
fn prefix() jinja.Value {
	return search.json_object({
		'last_as_prefix': jinja.from_bool(true)
	})
}

// Engine is the turbopuffer search.Engine.
pub struct Engine {
	settings config.Turbopuffer
}

// new returns the turbopuffer engine for settings.
pub fn new(settings config.Turbopuffer) &Engine {
	return &Engine{
		settings: settings
	}
}

// is_namespace reports whether name is a name Turbopuffer allows: at most
// 128 letters, digits, and the characters _ . -.
fn is_namespace(name string) bool {
	if name.len < 1 || name.len > 128 {
		return false
	}
	for c in name {
		if !(c.is_letter() || c.is_digit() || c in [`_`, `.`, `-`]) {
			return false
		}
	}
	return true
}

// send sends body with method to the route of the namespace called name,
// followed by rest, such as /query, and returns Turbopuffer's answer, or
// the error of the request or of an answer that isn't a success. A 404
// answer isn't an error when missing is true.
fn (e &Engine) send(ctx context.Context, method string, name string, rest string, body ?jinja.Value, missing bool) !&httpclient.Response {
	if !is_namespace(name) {
		return error('search: "${name}" isn\'t a Turbopuffer namespace, whose name has at most 128 letters, digits, and the characters _ . -: give the model a search_index method that returns one')
	}
	if e.settings.api_key == '' {
		return error('search: the turbopuffer engine has no API key: set TURBOPUFFER_API_KEY')
	}
	// Turbopuffer reads a namespace's metadata on its v1 API.
	route := (if method == 'GET' { '/v1/namespaces/' } else { '/v2/namespaces/' }) + name + rest
	region := if e.settings.region == '' { 'gcp-us-central1' } else { e.settings.region }
	mut c := httpclient.base_url('https://${region}.turbopuffer.com').token(e.settings.api_key).accept_json()
	if b := body {
		c = c.json(b)
	}
	sent := match method {
		'GET' { c.get(ctx, route) }
		'DELETE' { c.delete(ctx, route) }
		else { c.post(ctx, route) }
	}
	res := sent or {
		return error("search: couldn't reach Turbopuffer for `${method} ${route}`: ${err.msg()}")
	}
	if missing && res.status == 404 {
		return res
	}
	if res.status == 202 {
		return error('search: Turbopuffer answered `${method} ${route}` with HTTP 202, because the index the query needs is still building; try again shortly')
	}
	if !res.successful() {
		mut message := res.text().trim_space()
		if failure := jinja.from_json(res.body.bytestr()) {
			if text := search.json_get(failure, 'error').as_str() {
				if text != '' {
					message = text
				}
			}
		}
		return error('search: Turbopuffer answered `${method} ${route}` with HTTP ${res.status}: ${message}')
	}
	return res
}

// upsert writes documents to the namespace, with the schema the
// attributes derive. Turbopuffer creates a missing namespace.
pub fn (e &Engine) upsert(ctx context.Context, index &search.SearchIndex, documents []search.SearchDocument) ! {
	mut rows := []jinja.Value{cap: documents.len}
	for d in documents {
		mut row := map[string]jinja.Value{}
		for k, v in d.values {
			row[k] = search.json_value(v)
		}
		row['id'] = search.json_value(d.values[index.key.column] or { db.null })
		// Every row of a namespace with a vector attribute has a vector,
		// so a row without text has a zero vector, which ranks last, and
		// Turbopuffer refuses to embed empty text, so it embeds a space.
		if index.dimensions > 0 && (d.values[search.embedding_column] or { db.null }) is db.Null {
			row[search.embedding_column] = search.json_vector([]f32{len: index.dimensions})
		}
		if e.native(index) {
			joined := joined(index, d.values)
			row[native_input] = jinja.from_str(if joined == '' { ' ' } else { joined })
		}
		rows << search.json_object(row)
	}
	mut write := e.write(index)
	write['upsert_rows'] = jinja.from_seq(rows)
	e.send(ctx, 'POST', index.name, '', search.json_object(write), false)!
}

// write returns the parameters of a write to the namespace: the schema
// the attributes derive, and cosine distance for a namespace with
// vectors.
fn (e &Engine) write(index &search.SearchIndex) map[string]jinja.Value {
	mut write := {
		'schema': e.schema(index)
	}
	if index.dimensions > 0 || e.native(index) {
		write['distance_metric'] = jinja.from_str('cosine_distance')
	}
	return write
}

// native reports whether Turbopuffer embeds the index's documents: when
// the model doesn't embed it and TURBOPUFFER_EMBEDDING_MODEL names a
// model.
fn (e &Engine) native(index &search.SearchIndex) bool {
	return index.dimensions == 0 && e.settings.embedding_model != ''
}

// joined returns the text fields of the document values, joined with
// blank lines, which Turbopuffer embeds.
fn joined(index &search.SearchIndex, values map[string]db.Value) string {
	mut parts := []string{}
	for f in index.text() {
		value := values[f.column] or { db.null }
		if value is string {
			if value.trim_space() != '' {
				parts << value
			}
		}
	}
	return parts.join('\n\n')
}

// delete removes the documents with keys from the namespace.
pub fn (e &Engine) delete(ctx context.Context, index &search.SearchIndex, keys []db.Value) ! {
	e.send(ctx, 'POST', index.name, '', search.json_object({
		'deletes': jinja.from_seq(keys.map(search.json_value(it)))
	}), true)!
}

// search returns the ids of the documents that match request: ranked by
// BM25 with the fields' weights, by their nearest neighbors to the terms'
// embedding, or by both, fused by Turbopuffer's reciprocal rank fusion.
// Turbopuffer has no offsets, so it reads the matches up to the end of
// the page and keeps the page. Counting the matches is a second query.
pub fn (e &Engine) search(ctx context.Context, index &search.SearchIndex, request search.SearchRequest) !search.SearchHits {
	if request.terms != '' && request.orders.len > 0 {
		return error("search: Turbopuffer can't order a search of namespace ${index.name} with terms by `${request.orders[0].column}`; Turbopuffer ranks a query by its text or by one attribute, not both, so remove order_by, or use another engine")
	}
	if request.orders.len > 1 {
		return error('search: Turbopuffer orders a search of namespace ${index.name} by one attribute, but the search orders by `${request.orders[0].column}` and `${request.orders[1].column}`; keep one order_by')
	}
	if _ := request.min_similarity {
		return error('search: Turbopuffer has no similarity cutoff, so a search of namespace ${index.name} can\'t use min_similarity; remove min_similarity, or use another engine')
	}
	filter := filters(index, request.filters)

	// A page past the first max_window matches, such as one a reader
	// typed into the URL, is empty.
	mut keys := []string{}
	mut total := 0
	mut raw := jinja.none_value
	end := request.offset + request.limit
	window := if end < max_window { end } else { max_window }
	if request.offset < window {
		query := e.query(index, request, filter, window)!
		res := e.send(ctx, 'POST', index.name, '/query', query, true)!
		if res.status == 404 {
			return search.SearchHits{}
		}
		answer := jinja.from_json(res.body.bytestr()) or {
			return error("search: Turbopuffer's answer to a query of namespace ${index.name} isn't a query result: ${err.msg()}")
		}
		raw = answer
		mut rows := search.json_items(search.json_get(answer, 'rows'))
		// A reranked multi-query's answer is one combined list.
		results := search.json_items(search.json_get(answer, 'results'))
		if request.mode == .hybrid && results.len > 0 {
			rows = search.json_items(search.json_get(results[0], 'rows'))
		}
		if rows.len > window {
			rows = rows[..window].clone()
		}
		start := if request.offset < rows.len { request.offset } else { rows.len }
		for row in rows[start..] {
			keys << search.json_text(search.json_get(row, 'id'))
		}
		total = rows.len
	}
	if request.count {
		total = e.count(ctx, index, request, filter)!
	}
	return search.SearchHits{
		keys:  keys
		total: total
		raw:   raw
	}
}

// count returns how many documents match request, which passes filter,
// up to max_window. A BM25 query ranks the documents with any of the
// terms' tokens in a text field, or a word that starts with the last,
// above zero, and a nearest-neighbor query ranks every document.
fn (e &Engine) count(ctx context.Context, index &search.SearchIndex, request search.SearchRequest, filter ?jinja.Value) !int {
	mut matching := filter
	if request.terms != '' && request.mode == .text {
		tokens := index.text().map(jinja.from_seq([jinja.from_str(it.column),
			jinja.from_str('ContainsAnyToken'), jinja.from_str(request.terms), prefix()]))
		mut condition := if tokens.len == 1 {
			tokens[0]
		} else {
			jinja.from_seq([jinja.from_str('Or'), jinja.from_seq(tokens)])
		}
		if f := filter {
			condition = jinja.from_seq([jinja.from_str('And'), jinja.from_seq([f, condition])])
		}
		matching = condition
	}
	mut count := {
		'aggregate_by': search.json_object({
			'count': jinja.from_seq([jinja.from_str('Count')])
		})
	}
	if m := matching {
		count['filters'] = m
	}
	res := e.send(ctx, 'POST', index.name, '/query', search.json_object(count), false)!
	counted := jinja.from_json(res.body.bytestr()) or { jinja.none_value }
	n := search.json_int(search.json_get(search.json_get(counted, 'aggregations'), 'count')) or {
		return error("search: Turbopuffer's answer to a count of namespace ${index.name} isn't a count")
	}
	return if n < max_window { int(n) } else { max_window }
}

// query returns the query of request's first window matches that pass
// filter, with the application's options. A text search ranks by BM25,
// or without terms by its order, and a semantic search by the nearest
// neighbors to the terms' embedding. A hybrid search is a multi-query of
// both rankings, which Turbopuffer fuses by reciprocal rank fusion with
// the search's weights.
fn (e &Engine) query(index &search.SearchIndex, request search.SearchRequest, filter ?jinja.Value, window int) !jinja.Value {
	mut query := {
		'limit': jinja.from_int(window)
	}
	if f := filter {
		query['filters'] = f
	}
	if request.mode == .text && request.terms == '' {
		query['rank_by'] = order_by(index, request.orders)
	} else if request.mode == .text {
		query['rank_by'] = rank_by(index, request.terms)
	} else {
		nearest := if index.dimensions > 0 {
			jinja.from_seq([jinja.from_str(search.embedding_column), jinja.from_str('ANN'),
				search.json_vector(request.vector)])
		} else if e.settings.embedding_model != '' {
			jinja.from_seq([jinja.from_str(native_input), jinja.from_str('ANN'),
				jinja.from_seq([jinja.from_str('Embed'), jinja.from_str(request.terms)])])
		} else {
			return error('search: a semantic or hybrid search of namespace ${index.name} needs embeddings; give ${index.model} a search_embedding_dimensions method and set laravel.Options.search_embedder, or set TURBOPUFFER_EMBEDDING_MODEL to a model Turbopuffer embeds with')
		}
		if request.mode == .hybrid {
			mut text_query := query.clone()
			mut semantic_query := query.clone()
			text_query['rank_by'] = rank_by(index, request.terms)
			semantic_query['rank_by'] = nearest
			for k, v in request.options {
				text_query[k] = v
				semantic_query[k] = v
			}
			return search.json_object({
				'queries':   jinja.from_seq([search.json_object(text_query),
					search.json_object(semantic_query)])
				'rerank_by': jinja.from_seq([jinja.from_str('RRF'),
					search.json_object({
						'weights': jinja.from_seq([jinja.from_f64(request.text_weight),
							jinja.from_f64(request.semantic_weight)])
					})])
			})
		}
		query['rank_by'] = nearest
	}
	for k, v in request.options {
		query[k] = v
	}
	return search.json_object(query)
}

// rank_by returns the BM25 ranking of the terms in the text fields, each
// weighted by its weight. Each field adds the BM25 score of the terms and
// a score of 1 when it holds a word that starts with the terms' last
// word, so a reader typing "carb" finds carbonara. Turbopuffer scores a
// prefix match 1, which would replace a whole last word's BM25 score, so
// the prefix is only the last word, ranked beside the terms.
fn rank_by(index &search.SearchIndex, terms string) jinja.Value {
	words := terms.fields()
	last := words.last()
	mut ranks := []jinja.Value{}
	for f in index.text() {
		mut rank := jinja.from_seq([jinja.from_str('Sum'),
			jinja.from_seq([
				jinja.from_seq([jinja.from_str(f.column), jinja.from_str('BM25'),
					jinja.from_str(terms)]),
				jinja.from_seq([jinja.from_str(f.column), jinja.from_str('BM25'),
					jinja.from_str(last), prefix()]),
			])])
		if f.weight != 1 {
			rank = jinja.from_seq([jinja.from_str('Product'), jinja.from_int(f.weight), rank])
		}
		ranks << rank
	}
	if ranks.len == 1 {
		return ranks[0]
	}
	return jinja.from_seq([jinja.from_str('Sum'), jinja.from_seq(ranks)])
}

// order_by returns the ranking of a search without terms: by its one
// order, or by the key, ascending, as Scout's Turbopuffer engine lists
// them.
fn order_by(index &search.SearchIndex, orders []search.SearchOrder) jinja.Value {
	order := if orders.len > 0 {
		orders[0]
	} else {
		search.SearchOrder{
			column: index.key.column
		}
	}
	column := if order.column == index.key.column { 'id' } else { order.column }
	return jinja.from_seq([jinja.from_str(column), jinja.from_str(direction(order.desc))])
}

// filters returns the Turbopuffer filter that keeps the documents passing
// every filter, or none without any. A filter on the key compares the
// documents' ids.
fn filters(index &search.SearchIndex, all []search.SearchFilter) ?jinja.Value {
	mut conditions := []jinja.Value{cap: all.len}
	for f in all {
		attribute := if f.column == index.key.column { 'id' } else { f.column }
		op := match f.op {
			.equal { 'Eq' }
			.not_equal { 'NotEq' }
			.less { 'Lt' }
			.less_or_equal { 'Lte' }
			.greater { 'Gt' }
			.greater_or_equal { 'Gte' }
			.in_list { 'In' }
			.not_in_list { 'NotIn' }
		}
		value := if f.op == .in_list || f.op == .not_in_list {
			jinja.from_seq(f.values.map(search.json_value(it)))
		} else {
			search.json_value(f.value)
		}
		conditions << jinja.from_seq([jinja.from_str(attribute), jinja.from_str(op), value])
	}
	if conditions.len == 0 {
		return none
	}
	if conditions.len == 1 {
		return conditions[0]
	}
	return jinja.from_seq([jinja.from_str('And'), jinja.from_seq(conditions)])
}

// schema returns the namespace's schema: the type of the id and of each
// marked field, with full-text search for each text field, which stays
// filterable when it's marked filterable, and an ANN index for an
// embedding. With TURBOPUFFER_EMBEDDING_MODEL, a model that Laravel
// doesn't embed gets an attribute of its text that Turbopuffer embeds.
fn (e &Engine) schema(index &search.SearchIndex) jinja.Value {
	mut held := {
		'id': jinja.from_str(if index.key.kind == .integer { 'uint' } else { 'string' })
	}
	for f in index.fields {
		if f.column == index.key.column || f.column == 'id' {
			continue
		}
		if f.matching == .no_match {
			held[f.column] = jinja.from_str(match f.kind {
				.text { 'string' }
				.integer { 'int' }
				.float { 'float' }
				.boolean { 'bool' }
			})
			continue
		}
		mut attribute := {
			'type':             jinja.from_str('string')
			'full_text_search': jinja.from_bool(true)
		}
		if f.filter {
			attribute['filterable'] = jinja.from_bool(true)
		}
		held[f.column] = search.json_object(attribute)
	}
	if index.dimensions > 0 {
		held[search.embedding_column] = search.json_object({
			'type': jinja.from_str('[${index.dimensions}]f32')
			'ann':  jinja.from_bool(true)
		})
	}
	if e.native(index) {
		held[native_input] = search.json_object({
			'type':       jinja.from_str('string')
			'embed':      jinja.from_str(e.settings.embedding_model)
			'filterable': jinja.from_bool(false)
		})
	}
	return search.json_object(held)
}

// flush deletes the namespace, which the next write creates again.
pub fn (e &Engine) flush(ctx context.Context, index &search.SearchIndex) ! {
	e.delete_index(ctx, index.name)!
}

// sync_index creates the namespace when it's missing, and sends the
// schema the attributes derive, through a write without rows. Turbopuffer
// rejects a change it can't make, such as an attribute's new type.
pub fn (e &Engine) sync_index(ctx context.Context, index &search.SearchIndex) ! {
	res := e.send(ctx, 'GET', index.name, '/metadata', none, true)!
	mut write := e.write(index)
	if res.status == 404 {
		write['create_namespace'] = jinja.from_bool(true)
	}
	e.send(ctx, 'POST', index.name, '', search.json_object(write), false)!
}

// delete_index deletes the namespace called name. It deletes only that
// namespace, and a missing namespace isn't an error.
pub fn (e &Engine) delete_index(ctx context.Context, name string) !bool {
	res := e.send(ctx, 'DELETE', name, '', none, true)!
	return res.status != 404
}

// direction returns Turbopuffer's name of an order's direction.
fn direction(desc bool) string {
	return if desc { 'desc' } else { 'asc' }
}
