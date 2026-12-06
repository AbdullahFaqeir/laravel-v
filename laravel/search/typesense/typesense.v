// Module typesense provides the typesense search.Engine, which keeps each
// searchable model's documents in a Typesense collection.
//
// SEARCH_ENGINE=typesense selects it, and it reads TYPESENSE_HOST,
// TYPESENSE_PORT, TYPESENSE_PROTOCOL and TYPESENSE_API_KEY:
//
//	SEARCH_ENGINE=typesense
//	TYPESENSE_HOST=127.0.0.1
//	TYPESENSE_PORT=8108
//	TYPESENSE_PROTOCOL=http
//	TYPESENSE_API_KEY=xyz
//
// The engine derives each collection's schema from the model's search
// attributes: each marked field with the Typesense type of its V type, as
// a facet when it's filterable and with sort when it's sortable. The first
// write to a missing collection creates it, and search:index creates it or
// adds the fields an attribute added. Typesense stores the model's key as
// each document's id, as text.
//
// A model that Laravel embeds gets a float[] field called embedding, and
// semantic and hybrid searches send the terms' embedding in a vector_query
// through multi-search, since an embedding overflows a query string. A
// hybrid search's vector_query holds an alpha, the semantic weight's share
// of both weights, and Typesense fuses the text and semantic rankings
// itself. For a model that Laravel doesn't embed,
// TYPESENSE_EMBEDDING_MODEL names a model that Typesense embeds the text
// fields and the terms with, such as the built-in ts/all-MiniLM-L12-v2, in
// a field called embedding.
//
// The engine sends its requests through module httpclient, so
// httpclienttest records them in tests.
module typesense

import context
import net.urllib
import laravel.config
import laravel.db
import laravel.httpclient
import laravel.jinja
import laravel.jsontext
import laravel.search

// max_per_page is the most hits Typesense returns for one search request.
const max_per_page = 250

// neighbors is how many nearest neighbors a semantic or hybrid search
// asks for at least. Typesense counts only the neighbors it's asked for,
// which are as many as the page reaches without a k, so a paginator would
// find no page after the current one.
const neighbors = 1000

// native_field is the field that holds the embedding Typesense computes
// with TYPESENSE_EMBEDDING_MODEL.
const native_field = 'embedding'

// Engine is the typesense search.Engine.
pub struct Engine {
	settings config.Typesense
}

// new returns the typesense engine for settings.
pub fn new(settings config.Typesense) &Engine {
	return &Engine{
		settings: settings
	}
}

// no_key is the error of a request without an API key, which Typesense
// always needs.
fn no_key() IError {
	return error('search: the typesense engine has no API key: set TYPESENSE_API_KEY')
}

// client returns a client of the Typesense API.
fn (e &Engine) client() httpclient.Client {
	protocol := if e.settings.protocol == '' { 'http' } else { e.settings.protocol }
	host := if e.settings.host == '' { 'localhost' } else { e.settings.host }
	port := if e.settings.port == 0 { 8108 } else { e.settings.port }
	return httpclient.base_url('${protocol}://${host}:${port}').accept_json().header('X-TYPESENSE-API-KEY',
		e.settings.api_key)
}

// path returns the API path of the collection called name, followed by
// rest.
fn path(name string, rest string) string {
	return '/collections/' + urllib.path_escape(name) + rest
}

// upsert imports documents into the collection, replacing the documents
// with their ids, and creates the collection when it's missing.
pub fn (e &Engine) upsert(ctx context.Context, index &search.SearchIndex, documents []search.SearchDocument) ! {
	if e.settings.api_key == '' {
		return no_key()
	}
	mut lines := []string{cap: documents.len}
	mut unembedded := []db.Value{}
	for d in documents {
		mut values := d.values.clone()
		key := d.values[index.key.column] or { db.null }
		values['id'] = db.Value(text(key))
		if index.dimensions > 0 && (values[search.embedding_column] or { db.null }) is db.Null {
			// The field is optional, and Typesense rejects a null vector.
			values.delete(search.embedding_column)
			unembedded << key
		}
		lines << jsontext.encode(search.json_document(values))!
	}

	// Typesense's vector index keeps the vector of a document that an
	// upsert leaves without one, so those documents are deleted first.
	if unembedded.len > 0 {
		e.delete(ctx, index, unembedded)!
	}
	route := path(index.name, '/documents/import?action=upsert')
	body := (lines.join('\n') + '\n').bytes()
	mut sent := e.client().body(body, 'text/plain').post(ctx, route)
	if res := sent {
		if res.status == 404 {
			e.create(ctx, index)!
			sent = e.client().body(body, 'text/plain').post(ctx, route)
		}
	}
	res := answered(sent, 'POST', route)!
	for line in res.body.bytestr().split_into_lines() {
		if line.trim_space() == '' {
			continue
		}
		result := jinja.from_json(line) or {
			return error("search: Typesense's answer to `POST ${route}` isn't an import result: ${err.msg()}")
		}
		if !search.json_get(result, 'success').is_true() {
			message := search.json_get(result, 'error').as_str() or { '' }
			document := search.json_get(result, 'document').as_str() or { '' }
			return error("search: Typesense couldn't import a document into collection ${index.name}: ${message}: ${document}")
		}
	}
}

// delete removes the documents with keys from the collection.
pub fn (e &Engine) delete(ctx context.Context, index &search.SearchIndex, keys []db.Value) ! {
	if e.settings.api_key == '' {
		return no_key()
	}
	mut ids := []string{cap: keys.len}
	for key in keys {
		ids << quote(text(key))!
	}
	mut values := urllib.new_values()
	values.set('filter_by', 'id:=[' + ids.join(', ') + ']')
	e.delete_route(ctx, path(index.name, '/documents?' + values.encode()))!
}

// search returns the ids of the documents that match request, best match
// first, or in request's order. Typesense returns at most 250 hits a
// request, so a search for more sends a request for each 250.
pub fn (e &Engine) search(ctx context.Context, index &search.SearchIndex, request search.SearchRequest) !search.SearchHits {
	if e.settings.api_key == '' {
		return no_key()
	}
	mut params := parameters(index, request)!
	if request.mode != .text {
		e.semantic(index, request, mut params)!
	}

	mut keys := []string{}
	mut total := 0
	mut raw := jinja.none_value
	end := request.offset + request.limit
	for offset := request.offset; offset < end; offset += max_per_page {
		limit := if end - offset < max_per_page { end - offset } else { max_per_page }
		mut page := params.clone()
		if offset % limit == 0 {
			page['page'] = (offset / limit + 1).str()
			page['per_page'] = limit.str()
		} else {
			page['offset'] = offset.str()
			page['limit'] = limit.str()
		}
		for name, v in request.options {
			page[name] = option(v)
		}

		found := e.search_page(ctx, index, page)!
		if found.missing {
			break
		}
		answer := jinja.from_json(found.body) or {
			return error("search: Typesense's answer to a search of collection ${index.name} isn't a search result: ${err.msg()}")
		}
		if offset == request.offset {
			total = int(search.json_int(search.json_get(answer, 'found')) or { 0 })
			raw = answer
		}
		hits := search.json_items(search.json_get(answer, 'hits'))
		for hit in hits {
			keys << search.json_text(search.json_get(search.json_get(hit, 'document'), 'id'))
		}
		if hits.len < limit {
			break
		}
	}
	return search.SearchHits{
		keys:  keys
		total: total
		raw:   raw
	}
}

// Page is Typesense's answer to one search request, or the absence of
// the collection.
struct Page {
	body    string
	missing bool
}

// search_page sends the search with params, and returns Typesense's
// answer, or reports that the collection is missing. A search with a
// vector query goes through multi-search, in a JSON body, since an
// embedding overflows a query string.
fn (e &Engine) search_page(ctx context.Context, index &search.SearchIndex, params map[string]string) !Page {
	if 'vector_query' !in params {
		route := path(index.name, '/documents/search')
		mut values := httpclient.Values(map[string][]string{})
		for k, v in params {
			values[k] = [v]
		}
		sent := e.client().query(values).get(ctx, route)
		if res := sent {
			if res.status == 404 {
				return Page{
					missing: true
				}
			}
		}
		res := answered(sent, 'GET', route)!
		return Page{
			body: res.body.bytestr()
		}
	}

	mut one := map[string]jinja.Value{}
	one['collection'] = jinja.from_str(index.name)
	for k, v in params {
		one[k] = jinja.from_str(v)
	}
	res := answered(e.client().json(search.json_object({
		'searches': jinja.from_seq([search.json_object(one)])
	})).post(ctx, '/multi_search'), 'POST', '/multi_search')!
	answer := jinja.from_json(res.body.bytestr()) or { jinja.none_value }
	results := search.json_items(search.json_get(answer, 'results'))
	if results.len != 1 {
		return error("search: Typesense's answer to a multi-search of collection ${index.name} isn't one search result")
	}
	failure := search.json_get(results[0], 'error').as_str() or { '' }
	if failure != '' {
		code := search.json_int(search.json_get(results[0], 'code')) or { 0 }
		if code == 404 {
			return Page{
				missing: true
			}
		}
		return error('search: Typesense answered a search of collection ${index.name} with HTTP ${code}: ${failure}')
	}
	return Page{
		body: jinja.marshal(results[0])!
	}
}

// semantic sets the parameters of a semantic or hybrid search in params,
// as Scout's Typesense engine does. With the application's embeddings, a
// semantic search lists every document by its vector, and a hybrid search
// queries the text fields beside it. With Typesense's embeddings, a
// semantic search queries the embedding field with the terms, and a
// hybrid search queries it after the text fields, with a weight of 0. The
// vector_query holds the terms' embedding when the application embeds,
// how many neighbors to count, a hybrid search's alpha, the semantic
// weight's share of both weights, and min_similarity as a distance
// threshold.
fn (e &Engine) semantic(index &search.SearchIndex, request search.SearchRequest, mut params map[string]string) ! {
	mut vector := ''
	if index.dimensions > 0 {
		vector = request.vector.map(format_f32(it)).join(', ')
		if request.mode == .semantic {
			params['q'] = '*'
		}
	} else if e.settings.embedding_model == '' {
		return error('search: a semantic or hybrid search of collection ${index.name} needs embeddings; give ${index.model} a search_embedding_dimensions method and set laravel.Options.search_embedder, or set TYPESENSE_EMBEDDING_MODEL to a model Typesense embeds with, such as ts/all-MiniLM-L12-v2')
	} else if request.mode == .semantic {
		// Remote embedders reject prefix searches on embedding fields.
		params['query_by'] = native_field
		params.delete('query_by_weights')
		params['prefix'] = 'false'
	} else {
		query_by := params['query_by'] or { '' }
		fields := query_by.split(',').len
		params['query_by'] = query_by + ',' + native_field
		if weights := params['query_by_weights'] {
			params['query_by_weights'] = weights + ',0'
		}
		params['prefix'] = 'true,'.repeat(fields) + 'false'
	}

	reach := request.offset + request.limit
	mut options := ['k: ${if reach > neighbors { reach } else { neighbors }}']
	if request.mode == .hybrid {
		options << 'alpha: ' +
			format_f64(request.semantic_weight / (request.text_weight + request.semantic_weight))
	}
	if similarity := request.min_similarity {
		options << 'distance_threshold: ' + format_f64(1 - similarity)
	}
	mut parts := [vector + ']']
	parts << options
	params['vector_query'] = search.embedding_column + ':([' + parts.join(', ') + ')'
	params['exclude_fields'] = search.embedding_column
}

// parameters returns the search parameters of request, without its page:
// the terms, the fields to query with their weights, and the filters and
// orders.
fn parameters(index &search.SearchIndex, request search.SearchRequest) !map[string]string {
	text_fields := searched(index)
	// Typesense lists every document for the query *.
	mut params := {
		'q':        if request.terms == '' { '*' } else { request.terms }
		'query_by': text_fields.map(it.column).join(',')
	}
	if text_fields.any(it.weight != 1) {
		params['query_by_weights'] = text_fields.map(it.weight.str()).join(',')
	}
	mut conditions := []string{}
	for f in request.filters {
		conditions << filter(index, f)!
	}
	if conditions.len > 0 {
		params['filter_by'] = conditions.join(' && ')
	}
	mut orders := []string{}
	for o in request.orders {
		if o.column == index.key.column {
			return error("search: Typesense keeps the key of collection ${index.name} as each document's id, which it can't sort by; sort by a field marked `sortable`, such as `created_at`")
		}
		orders << o.column + ':' + if o.desc { 'desc' } else { 'asc' }
	}
	if orders.len > 0 {
		params['sort_by'] = orders.join(',')
	}
	return params
}

// searched returns the fields that a search queries, and that Typesense
// embeds, with the heaviest first.
fn searched(index &search.SearchIndex) []search.SearchField {
	text_fields := index.text()
	mut weights := text_fields.map(it.weight)
	weights.sort(a > b)
	mut out := []search.SearchField{cap: text_fields.len}
	mut seen := map[int]bool{}
	for w in weights {
		if w in seen {
			continue
		}
		seen[w] = true
		out << text_fields.filter(it.weight == w)
	}
	return out
}

// filter returns the Typesense filter expression of f. A filter on the
// key compares the documents' ids.
fn filter(index &search.SearchIndex, f search.SearchFilter) !string {
	key := f.column == index.key.column
	column := if key { 'id' } else { f.column }
	if f.op == .in_list || f.op == .not_in_list {
		op := if f.op == .in_list { '=' } else { '!=' }
		mut list := []string{cap: f.values.len}
		for v in f.values {
			list << literal(v, key)!
		}
		return '${column}:${op}[${list.join(', ')}]'
	}
	if f.op != .equal && f.op != .not_equal {
		if key {
			return error("search: Typesense keeps the key of collection ${index.name} as each document's id, which it compares only as text; filter the key with where_eq, where_ne, where_in, or where_not_in")
		}
		if field := index.field(f.column) {
			if field.kind == .text {
				return error("search: Typesense compares the text of `${field.column}` in collection ${index.name} only for equality, so it can't filter it by ${f.op.str()}; filter it with where_eq, where_ne, where_in, or where_not_in")
			}
		}
	}
	op := match f.op {
		.equal { ':=' }
		.not_equal { ':!=' }
		.less { ':<' }
		.less_or_equal { ':<=' }
		.greater { ':>' }
		.greater_or_equal { ':>=' }
		else { '' }
	}
	return column + op + literal(f.value, key)!
}

// literal returns v as a Typesense filter value: a string, and the key, in
// backticks, and anything else as text.
fn literal(v db.Value, key bool) !string {
	if v is string || key {
		return quote(text(v))
	}
	return text(v)
}

// quote returns s as a Typesense string literal, in backticks. Typesense
// can't escape a backtick, so a string with one is an error.
fn quote(s string) !string {
	if s.contains('`') {
		return error('search: Typesense can\'t filter by "${s}", because it has no way to escape its backtick')
	}
	return '`' + s + '`'
}

// text returns v, as documents hold it, as text, such as 1042 for 1042.
fn text(v db.Value) string {
	return match v {
		string { v }
		db.Null { '<nil>' }
		else { search.json_text(search.json_value(v)) }
	}
}

// option returns v, an option's value, as a query parameter: a string as
// itself, a list of strings as its elements joined with commas, and
// anything else as JSON.
fn option(v jinja.Value) string {
	if s := v.as_str() {
		return s
	}
	items := search.json_items(v)
	if v.kind() == .seq && items.all(it.kind() == .string) {
		return items.map(it.as_str() or { '' }).join(',')
	}
	return jsontext.encode(v) or { v.str() }
}

// format_f32 writes a vector's component as Go's strconv writes a
// float32: its shortest decimal, without a trailing .0.
fn format_f32(c f32) string {
	s := c.str()
	return if s.ends_with('.0') { s[..s.len - 2] } else { s }
}

// format_f64 writes a number as Go's strconv.FormatFloat(f, 'f', -1, 64)
// does.
fn format_f64(f f64) string {
	s := f.str()
	if s.contains('e') {
		return f.strlong()
	}
	return if s.ends_with('.0') { s[..s.len - 2] } else { s }
}

// flush deletes every document of the collection, and keeps the
// collection with its schema. A missing collection isn't an error.
pub fn (e &Engine) flush(ctx context.Context, index &search.SearchIndex) ! {
	if e.settings.api_key == '' {
		return no_key()
	}
	e.delete_route(ctx, path(index.name, '/documents?truncate=true'))!
}

// sync_index creates the collection when it's missing. When it exists,
// it adds the fields of the schema the attributes derive that the
// collection doesn't have, as optional fields, since the documents it
// holds lack them, and leaves the others as they are, so a field whose
// type changed fails Typesense's next write of it.
pub fn (e &Engine) sync_index(ctx context.Context, index &search.SearchIndex) ! {
	if e.settings.api_key == '' {
		return no_key()
	}
	route := path(index.name, '')
	found := e.client().get(ctx, route)
	if res := found {
		if res.status == 404 {
			e.create(ctx, index)!
			return
		}
	}
	res := answered(found, 'GET', route)!
	existing := jinja.from_json(res.body.bytestr()) or {
		return error("search: Typesense's answer to `GET ${route}` isn't a collection: ${err.msg()}")
	}
	names := search.json_items(search.json_get(existing, 'fields')).map(search.json_get(it,
		'name').as_str() or { '' })
	mut missing := []jinja.Value{}
	for f in e.fields(index) {
		if f.name !in names {
			// Typesense computes a field it embeds for every document, so
			// only the other new fields are optional.
			missing << Field{
				...f
				optional: f.optional || f.embed.len == 0
			}.json()
		}
	}
	if missing.len == 0 {
		return
	}
	answered(e.client().json(search.json_object({
		'fields': jinja.from_seq(missing)
	})).patch(ctx, route), 'PATCH', route)!
}

// create creates the collection with the schema the attributes derive.
fn (e &Engine) create(ctx context.Context, index &search.SearchIndex) ! {
	sent := e.client().json(e.schema(index)).post(ctx, '/collections')
	if res := sent {
		if res.status == 409 {
			return
		}
	}
	answered(sent, 'POST', '/collections')!
}

// Field is a field of a collection's schema.
struct Field {
	name     string
	kind     string
	facet    bool
	sort     bool
	optional bool
	// num_dim is a vector field's dimensions, which Typesense works out
	// for a field it embeds.
	num_dim int
	// embed lists the fields Typesense embeds the field from, with
	// model, or is empty.
	embed []string
	model string
}

fn (f Field) json() jinja.Value {
	mut held := {
		'name':     jinja.from_str(f.name)
		'type':     jinja.from_str(f.kind)
		'facet':    jinja.from_bool(f.facet)
		'sort':     jinja.from_bool(f.sort)
		'optional': jinja.from_bool(f.optional)
	}
	if f.num_dim != 0 {
		held['num_dim'] = jinja.from_int(f.num_dim)
	}
	if f.embed.len > 0 {
		held['embed'] = search.json_object({
			'from':         search.json_strings(f.embed)
			'model_config': search.json_object({
				'model_name': jinja.from_str(f.model)
			})
		})
	}
	return search.json_object(held)
}

// fields returns the fields of the collection's schema: a field for each
// marked field other than the key, with its Typesense type, string,
// int64, float, bool or float[], a facet when it's marked filterable,
// sort when it's marked sortable, and optional when it's an option or an
// embedding. With TYPESENSE_EMBEDDING_MODEL, a model that Laravel doesn't
// embed gets an embedding field that Typesense embeds from the text
// fields.
fn (e &Engine) fields(index &search.SearchIndex) []Field {
	mut fields := []Field{}
	for f in index.fields {
		if f.column == index.key.column || f.column == 'id' {
			continue
		}
		kind := match f.kind {
			.text { 'string' }
			.integer { 'int64' }
			.float { 'float' }
			.boolean { 'bool' }
		}
		fields << Field{
			name:     f.column
			kind:     kind
			facet:    f.filter
			sort:     f.sort
			optional: f.optional
		}
	}
	if index.dimensions > 0 {
		fields << Field{
			name:     search.embedding_column
			kind:     'float[]'
			optional: true
			num_dim:  index.dimensions
		}
	} else if e.settings.embedding_model != '' {
		fields << Field{
			name:  native_field
			kind:  'float[]'
			embed: searched(index).map(it.column)
			model: e.settings.embedding_model
		}
	}
	return fields
}

// schema returns the schema of the collection that sync_index and the
// first write create: its name and its fields.
fn (e &Engine) schema(index &search.SearchIndex) jinja.Value {
	return search.json_object({
		'name':   jinja.from_str(index.name)
		'fields': jinja.from_seq(e.fields(index).map(it.json()))
	})
}

// delete_index deletes the collection called name, and reports whether
// it existed. A missing collection isn't an error.
pub fn (e &Engine) delete_index(ctx context.Context, name string) !bool {
	if e.settings.api_key == '' {
		return no_key()
	}
	route := path(name, '')
	sent := e.client().delete(ctx, route)
	if res := sent {
		if res.status == 404 {
			return false
		}
	}
	answered(sent, 'DELETE', route)!
	return true
}

// delete_route sends a DELETE request to route. A missing collection
// isn't an error.
fn (e &Engine) delete_route(ctx context.Context, route string) ! {
	sent := e.client().delete(ctx, route)
	if res := sent {
		if res.status == 404 {
			return
		}
	}
	answered(sent, 'DELETE', route)!
}

// answered returns Typesense's answer to the request to route, or the
// error of the request, or of an answer that isn't a success.
fn answered(sent !&httpclient.Response, method string, route string) !&httpclient.Response {
	res := sent or {
		return error("search: couldn't reach Typesense for `${method} ${route}`: ${err.msg()}")
	}
	if res.successful() {
		return res
	}
	mut message := res.text().trim_space()
	if failure := jinja.from_json(res.body.bytestr()) {
		if text := search.json_get(failure, 'message').as_str() {
			if text != '' {
				message = text
			}
		}
	}
	return error('search: Typesense answered `${method} ${route}` with HTTP ${res.status}: ${message}')
}
