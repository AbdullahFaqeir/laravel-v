// Module meilisearch provides the meilisearch search.Engine, which keeps
// each searchable model's documents in a Meilisearch index.
//
// SEARCH_ENGINE=meilisearch selects it, and it reads MEILISEARCH_HOST and
// MEILISEARCH_KEY:
//
//	SEARCH_ENGINE=meilisearch
//	MEILISEARCH_HOST=http://127.0.0.1:7700
//	MEILISEARCH_KEY=masterKey
//
// Run search:index after deploying, which creates each index and sets its
// searchable, filterable and sortable attributes from the model's search
// attributes. Meilisearch rejects a filter or a sort on an attribute it
// wasn't told about. The engine sends its requests through module
// httpclient, so httpclienttest records them in tests.
//
// A model that Laravel embeds gets a userProvided embedder called
// embedding, which search:index adds to the index, and documents hold
// their embedding under _vectors. A semantic or hybrid search sends the
// terms' embedding with Meilisearch's hybrid parameter, whose
// semanticRatio is 1 for a semantic search and the semantic weight's share
// of both weights for a hybrid one, and min_similarity as the
// rankingScoreThreshold.
//
// The search:index command creates each index and sends its settings.
// Options merge into each search, replacing Laravel's parameters of the
// same name. Meilisearch adds documents to an index in the background, so
// a search may not find a write for a moment.
//
// For a model that Laravel doesn't embed, Meilisearch embeds the
// documents and the terms itself. With MEILISEARCH_EMBEDDING_SOURCE set to
// huggingFace or openAi, search:index sets up an embedder named laravel,
// whose documentTemplate joins the model's text fields with blank lines.
// It compares every setting but the API key, which Meilisearch masks, and
// sends the embedder only when one differs. MEILISEARCH_EMBEDDER instead
// names an embedder that the application set up in the index's settings.
module meilisearch

import context
import net.urllib
import time
import laravel.config
import laravel.db
import laravel.httpclient
import laravel.jinja
import laravel.search

// Engine is the meilisearch search.Engine.
pub struct Engine {
	settings config.Meilisearch
}

// new returns the meilisearch engine for settings.
pub fn new(settings config.Meilisearch) &Engine {
	return &Engine{
		settings: settings
	}
}

// client returns a client of the Meilisearch API.
fn (e &Engine) client() httpclient.Client {
	host := if e.settings.host == '' { 'http://localhost:7700' } else { e.settings.host }
	c := httpclient.base_url(host.trim_right('/')).accept_json()
	if e.settings.key != '' {
		return c.token(e.settings.key)
	}
	return c
}

// path returns the API path of the index called name, followed by rest.
fn path(name string, rest string) string {
	return '/indexes/' + urllib.path_escape(name) + rest
}

// upsert adds documents to the index, replacing the documents with their
// keys. Meilisearch creates a missing index.
pub fn (e &Engine) upsert(ctx context.Context, index &search.SearchIndex, documents []search.SearchDocument) ! {
	mut body := []jinja.Value{cap: documents.len}
	for d in documents {
		if index.dimensions > 0 {
			mut values := d.values.clone()
			embedding := values[search.embedding_column] or { db.null }
			values.delete(search.embedding_column)
			body << search.json_merged(search.json_document(values), {
				'_vectors': search.json_object({
					search.embedding_column: search.json_value(embedding)
				})
			})
		} else {
			body << search.json_document(d.values)
		}
	}
	route := path(index.name, '/documents?primaryKey=' + urllib.query_escape(index.key.column))
	answered(e.client().json(jinja.from_seq(body)).post(ctx, route), 'POST', route)!
}

// delete removes the documents with keys from the index.
pub fn (e &Engine) delete(ctx context.Context, index &search.SearchIndex, keys []db.Value) ! {
	route := path(index.name, '/documents/delete-batch')
	answered(e.client().json(jinja.from_seq(keys.map(search.json_value(it)))).post(ctx,
		route), 'POST', route)!
}

// search returns the keys of the documents that match request, best
// match first, or in request's order.
pub fn (e &Engine) search(ctx context.Context, index &search.SearchIndex, request search.SearchRequest) !search.SearchHits {
	mut body := map[string]jinja.Value{}
	body['q'] = jinja.from_str(request.terms)
	filter := filters(request.filters)
	if filter != '' {
		body['filter'] = jinja.from_str(filter)
	}
	if request.orders.len > 0 {
		mut sort := request.orders.map(it.column + ':' + direction(it.desc))
		// Meilisearch breaks ties oldest key first, and Laravel newest.
		if !request.orders.any(it.column == index.key.column) {
			sort << index.key.column + ':desc'
		}
		body['sort'] = search.json_strings(sort)
	}
	if request.mode != .text {
		e.semantic(index, request, mut body)!
	}
	// Pages count every match, which offset and limit only estimate.
	if request.offset % request.limit == 0 {
		body['page'] = jinja.from_int(request.offset / request.limit + 1)
		body['hitsPerPage'] = jinja.from_int(request.limit)
	} else {
		body['offset'] = jinja.from_int(request.offset)
		body['limit'] = jinja.from_int(request.limit)
	}
	for k, v in request.options {
		body[k] = v
	}

	route := path(index.name, '/search')
	sent := e.client().json(search.json_object(body)).post(ctx, route)
	if res := sent {
		if res.status == 404 && code(res) == 'index_not_found' {
			return search.SearchHits{}
		}
	}
	res := answered(sent, 'POST', route)!
	raw := jinja.from_json(res.body.bytestr()) or {
		return error("search: Meilisearch's answer to `POST ${route}` isn't a search result: ${err.msg()}")
	}
	if raw.kind() != .map {
		return error("search: Meilisearch's answer to `POST ${route}` isn't a search result: it isn't an object")
	}
	mut total := int(search.json_int(search.json_get(raw, 'estimatedTotalHits')) or { 0 })
	if count := search.json_int(search.json_get(raw, 'totalHits')) {
		total = int(count)
	}
	mut keys := []string{}
	for hit in search.json_items(search.json_get(raw, 'hits')) {
		keys << search.json_text(search.json_get(hit, index.key.column))
	}
	return search.SearchHits{
		keys:  keys
		total: total
		raw:   raw
	}
}

// semantic adds the parameters of a semantic or hybrid search to body:
// the embedder with its semantic ratio, 1 for a semantic search and the
// semantic weight's share for a hybrid one, the terms' embedding when the
// application embeds, and the search's least similarity as a ranking
// score threshold.
fn (e &Engine) semantic(index &search.SearchIndex, request search.SearchRequest, mut body map[string]jinja.Value) ! {
	mut embedder := match e.settings.embedder {
		config.HuggingFaceEmbedder, config.OpenAIEmbedder { laravel_embedder }
		config.NamedEmbedder { e.settings.embedder.name }
		config.NoMeilisearchEmbedder { '' }
	}
	if index.dimensions > 0 {
		embedder = search.embedding_column
		body['vector'] = search.json_vector(request.vector)
	} else if embedder == '' {
		return error("search: a semantic or hybrid search of index ${index.name} needs embeddings; give ${index.model} a search_embedding_dimensions method and set laravel.Options.search_embedder, or set MEILISEARCH_EMBEDDING_SOURCE to huggingFace or openAi so search:index sets up an embedder, or MEILISEARCH_EMBEDDER to an embedder in the index's settings")
	}
	ratio := if request.mode == .hybrid {
		request.semantic_weight / (request.text_weight + request.semantic_weight)
	} else {
		1.0
	}
	body['hybrid'] = search.json_object({
		'embedder':      jinja.from_str(embedder)
		'semanticRatio': jinja.from_f64(ratio)
	})
	if similarity := request.min_similarity {
		body['rankingScoreThreshold'] = jinja.from_f64(similarity)
	}
}

// flush removes every document from the index. Meilisearch deletes them
// in a task, which fails without harm when the index is missing.
pub fn (e &Engine) flush(ctx context.Context, index &search.SearchIndex) ! {
	e.delete_route(ctx, path(index.name, '/documents'))!
}

// sync_index creates the index when it's missing, with the model's key as
// its primary key, and sends its searchable attributes, heaviest first,
// and its filterable and sortable attributes, each with the key. It moves
// sort to the front of the index's ranking rules, so an order replaces
// relevance rather than breaking its ties. It sends the embedders only
// when they differ, so Meilisearch doesn't embed every document again. It
// waits for the tasks it queues to finish, so a search after it uses the
// new settings.
pub fn (e &Engine) sync_index(ctx context.Context, index &search.SearchIndex) ! {
	mut route := path(index.name, '')
	found := e.client().get(ctx, route)
	mut missing := false
	if res := found {
		missing = res.status == 404
	}
	if missing {
		created := answered(e.client().json(search.json_object({
			'uid':        jinja.from_str(index.name)
			'primaryKey': jinja.from_str(index.key.column)
		})).post(ctx, '/indexes'), 'POST', '/indexes')!
		// The index exists once Meilisearch runs the task that creates
		// it, and its settings come from it.
		e.await(ctx, index, created.body.bytestr(), 'create')!
	} else {
		answered(found, 'GET', route)!
	}

	route = path(index.name, '/settings')
	res := answered(e.client().get(ctx, route), 'GET', route)!
	current := jinja.from_json(res.body.bytestr()) or {
		return error("search: Meilisearch's answer to `GET ${route}` isn't an index's settings: ${err.msg()}")
	}
	mut want := settings(index, e.settings.embedder)
	embedders := want['embedders'] or { search.json_object({}) }
	want.delete('embedders')
	// Meilisearch ranks by relevance before it sorts, and an order
	// replaces relevance, so sort goes first among the index's ranking
	// rules.
	mut rules := ['sort']
	for rule in search.json_items(search.json_get(current, 'rankingRules')) {
		text := rule.as_str() or { continue }
		if text != 'sort' {
			rules << text
		}
	}
	want['rankingRules'] = search.json_strings(rules)
	changed := changed_embedders(search.json_get(current, 'embedders'), embedders)
	if changed.len > 0 {
		want['embedders'] = search.json_object(changed)
	}
	patched := answered(e.client().json(search.json_object(want)).patch(ctx, route), 'PATCH',
		route)!
	e.await(ctx, index, patched.body.bytestr(), 'update the settings of')!
}

// changed_embedders returns the embedders of want that differ from the
// index's current ones, and null for the embedder search:index set up
// when MEILISEARCH_EMBEDDING_SOURCE is no longer set, so it goes.
fn changed_embedders(current jinja.Value, want jinja.Value) map[string]jinja.Value {
	mut changed := map[string]jinja.Value{}
	if search.json_has(current, laravel_embedder) && !search.json_has(want, laravel_embedder) {
		changed[laravel_embedder] = jinja.none_value
	}
	for name in search.json_keys(want) {
		embedder := search.json_get(want, name)
		have := search.json_get(current, name)
		for field in search.json_keys(embedder) {
			// Meilisearch masks the API key it answers with.
			if field == 'apiKey' {
				continue
			}
			if !search.json_has(have, field)
				|| marshal(search.json_get(have, field)) != marshal(search.json_get(embedder, field)) {
				changed[name] = embedder
			}
		}
	}
	return changed
}

fn marshal(v jinja.Value) string {
	return jinja.marshal(v) or { '' }
}

// await waits for the task whose taskUid answer holds, which does what to
// the index, such as create, to finish. Another process creating the
// index first counts as created.
fn (e &Engine) await(ctx context.Context, index &search.SearchIndex, answer string, what string) ! {
	enqueued := jinja.from_json(answer) or { jinja.none_value }
	uid := search.json_int(search.json_get(enqueued, 'taskUid')) or {
		return error("search: Meilisearch's answer to the request to ${what} index ${index.name} isn't a task: it has no taskUid")
	}
	route := '/tasks/${uid}'
	for {
		res := answered(e.client().get(ctx, route), 'GET', route)!
		task := jinja.from_json(res.body.bytestr()) or {
			return error("search: Meilisearch's answer to `GET ${route}` isn't a task: ${err.msg()}")
		}
		status := search.json_get(task, 'status').as_str() or { '' }
		match status {
			'succeeded' {
				return
			}
			'failed', 'canceled' {
				failure := search.json_get(task, 'error')
				if (search.json_get(failure, 'code').as_str() or { '' }) == 'index_already_exists' {
					return
				}
				message := search.json_get(failure, 'message').as_str() or { status }
				return error("search: Meilisearch didn't ${what} index ${index.name}: ${message}")
			}
			else {}
		}
		done := ctx.done()
		select {
			_ := <-done {
				return ctx.err()
			}
			50 * time.millisecond {}
		}
	}
}

// settings returns the attributes that sync_index sets: the
// searchableAttributes, the text fields with the heaviest first; the
// filterableAttributes, the key and the fields marked filterable; the
// sortableAttributes, the key and the fields marked sortable; and for a
// model that Laravel embeds, a userProvided embedder called embedding, or
// else the embedder that search:index sets up from embedder.
fn settings(index &search.SearchIndex, embedder config.MeilisearchEmbedder) map[string]jinja.Value {
	mut text := index.text()
	// A stable sort, heaviest first, as the Go port's.
	mut searchable := []string{}
	mut weights := text.map(it.weight)
	weights.sort(a > b)
	mut seen := map[int]bool{}
	for w in weights {
		if w in seen {
			continue
		}
		seen[w] = true
		for f in text {
			if f.weight == w {
				searchable << f.column
			}
		}
	}
	mut filterable := [index.key.column]
	mut sortable := [index.key.column]
	for f in index.fields {
		if f.filter && f.column != index.key.column {
			filterable << f.column
		}
		if f.sort && f.column != index.key.column {
			sortable << f.column
		}
	}
	mut all := {
		'searchableAttributes': search.json_strings(searchable)
		'filterableAttributes': search.json_strings(filterable)
		'sortableAttributes':   search.json_strings(sortable)
	}
	if index.dimensions > 0 {
		all['embedders'] = search.json_object({
			search.embedding_column: search.json_object({
				'source':     jinja.from_str('userProvided')
				'dimensions': jinja.from_int(index.dimensions)
			})
		})
	} else if native := native_embedder(index, embedder) {
		all['embedders'] = search.json_object({
			laravel_embedder: native
		})
	}
	text = []
	return all
}

// laravel_embedder names the embedder that search:index sets up from a
// config.HuggingFaceEmbedder or a config.OpenAIEmbedder.
const laravel_embedder = 'laravel'

// native_embedder returns the settings of the embedder that search:index
// sets up for index from embedder, or none when the application sets up
// its own, or has none. Its documentTemplate holds the index's text
// fields, in order, joined with blank lines.
fn native_embedder(index &search.SearchIndex, embedder config.MeilisearchEmbedder) ?jinja.Value {
	mut settings := map[string]jinja.Value{}
	match embedder {
		config.HuggingFaceEmbedder {
			settings['source'] = jinja.from_str('huggingFace')
			settings['model'] = jinja.from_str(embedder.model)
		}
		config.OpenAIEmbedder {
			settings['source'] = jinja.from_str('openAi')
			settings['model'] = jinja.from_str(embedder.model)
			settings['apiKey'] = jinja.from_str(embedder.api_key)
		}
		else {
			return none
		}
	}
	settings['documentTemplate'] = jinja.from_str(index.text().map('{{doc.${it.column}}}').join('\n\n'))
	return search.json_object(settings)
}

// delete_index deletes the index called name. Meilisearch accepts the
// deletion of a missing index as a task that fails later, so delete_index
// first asks whether the index exists.
pub fn (e &Engine) delete_index(ctx context.Context, name string) !bool {
	route := path(name, '')
	found := e.client().get(ctx, route)
	if res := found {
		if res.status == 404 {
			return false
		}
	}
	answered(found, 'GET', route)!
	e.delete_route(ctx, route)!
	return true
}

// delete_route sends a DELETE request to route. Meilisearch deletes in a
// task, and answers 404 for a missing index, which isn't an error.
fn (e &Engine) delete_route(ctx context.Context, route string) ! {
	sent := e.client().delete(ctx, route)
	if res := sent {
		if res.status == 404 {
			return
		}
	}
	answered(sent, 'DELETE', route)!
}

// filters returns the Meilisearch filter expression that keeps the
// documents passing every filter, or '' without any.
fn filters(all []search.SearchFilter) string {
	mut conditions := []string{cap: all.len}
	for f in all {
		if f.op == .in_list || f.op == .not_in_list {
			list := f.values.map(literal(it))
			conditions << '${f.column} ${f.op.str().to_upper()} [${list.join(', ')}]'
			continue
		}
		conditions << f.column + f.op.str() + literal(f.value)
	}
	return conditions.join(' AND ')
}

// literal returns v, as documents hold it, as a Meilisearch filter value:
// a quoted string with its quotes and backslashes escaped, or a number or
// a boolean as itself.
fn literal(v db.Value) string {
	return match v {
		string { '"' + v.replace('\\', '\\\\').replace('"', '\\"') + '"' }
		else { search.json_text(search.json_value(v)) }
	}
}

fn direction(desc bool) string {
	return if desc { 'desc' } else { 'asc' }
}

// code returns the code of a Meilisearch error, such as index_not_found.
fn code(res &httpclient.Response) string {
	failure := jinja.from_json(res.body.bytestr()) or { return '' }
	return search.json_get(failure, 'code').as_str() or { '' }
}

// answered returns Meilisearch's answer to the request to route, or the
// error of the request, or of an answer that isn't a success.
fn answered(sent !&httpclient.Response, method string, route string) !&httpclient.Response {
	res := sent or {
		return error("search: couldn't reach Meilisearch for `${method} ${route}`: ${err.msg()}")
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
	return error('search: Meilisearch answered `${method} ${route}` with HTTP ${res.status}: ${message}')
}
