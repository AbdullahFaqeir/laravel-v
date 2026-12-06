module search

import context
import laravel.db

// Embedder turns text into embeddings, the vectors that semantic and
// hybrid searches compare. Set laravel.Options.search_embedder to one
// that calls your embedding provider:
//
//	struct OpenAIEmbedder {
//		key string
//	}
//
//	fn (e OpenAIEmbedder) embed(ctx context.Context, texts []string) ![]db.Vector {
//		// Ask the provider for one embedding of each text...
//	}
//
// Laravel embeds a searchable model's text when it syncs the model, and
// a search's terms when the search runs. An Embedder is safe for
// concurrent use.
pub interface Embedder {
	// embed returns one embedding for each of texts, in order, each with
	// the dimensions the model's search_embedding_dimensions returns.
	// Laravel passes at most 100 texts at a time.
	embed(ctx context.Context, texts []string) ![]db.Vector
}

// embed_batch is how many texts Laravel embeds at once.
const embed_batch = 100

// default_min_similarity is a semantic search's least similarity without
// min_similarity.
const default_min_similarity = 0.4

// fused_hits is how many of the text matches and of the semantic matches
// a hybrid search fuses, and so how many matches it has at most.
const fused_hits = 1000

// rank_constant damps reciprocal rank fusion, so the first few ranks
// don't outweigh the rest.
const rank_constant = 60

// no_embedder is the error of a search or sync of ix that needs
// embeddings, as what describes, when the application has no embedder.
fn no_embedder(ix &Indexed, what string) IError {
	return error('search: a ${what} of `${ix.model.type_name}` needs embeddings, and the application has no embedder; set laravel.Options.search_embedder to a search.Embedder that calls your embedding provider')
}

// embed returns the embeddings of texts from the application's embedder,
// at most embed_batch at a time, and checks that there's one with ix's
// dimensions for each text.
fn (s &Searcher) embed(ctx context.Context, ix &Indexed, texts []string) ![]db.Vector {
	embedder := s.cfg.embedder or { return no_embedder(ix, 'sync') }
	mut all := []db.Vector{cap: texts.len}
	for start := 0; start < texts.len; start += embed_batch {
		end := if start + embed_batch < texts.len { start + embed_batch } else { texts.len }
		batch := texts[start..end]
		vectors := embedder.embed(ctx, batch) or {
			return error('search: embedding ${batch.len} texts for `${ix.model.type_name}`: ${err.msg()}')
		}
		if vectors.len != batch.len {
			return error('search: the embedder returned ${vectors.len} embeddings for ${batch.len} texts of `${ix.model.type_name}`; return one embedding for each text, in order')
		}
		for v in vectors {
			if v.components.len != ix.dimensions {
				return error('search: the embedder returned an embedding of ${v.components.len} dimensions for `${ix.model.type_name}`, whose search_embedding_dimensions returns ${ix.dimensions}; return the dimensions your embedding model returns')
			}
		}
		all << vectors
	}
	return all
}

// embed_rows embeds the rows that a sync read, whose texts are texts,
// and sets each embedding in the row's document, or on the database
// engine stores it in the row's embedding column with a query, which
// dispatches no model events. A row without text to embed has no
// embedding in its document, and NULL in its column.
fn (s &Searcher) embed_rows(ctx context.Context, ix &Indexed, texts []string, mut documents []SearchDocument) ! {
	mut wanted := []string{}
	mut embedded := []int{}
	for i, text in texts {
		documents[i].values[embedding_column] = db.null
		if text.trim_space() != '' {
			wanted << text
			embedded << i
		}
	}
	if wanted.len > 0 {
		vectors := s.embed(ctx, ix, wanted)!
		for j, i in embedded {
			documents[i].values[embedding_column] = db.Value(vectors[j])
		}
	}
	if s.engine != none {
		return
	}
	// A row without text stores NULL, so it loses the embedding of the
	// text it had.
	for d in documents {
		embedding := d.values[embedding_column] or { db.null }
		db.table(ix.model.table).where(ix.key.column, '=', d.key).update(ctx, {
			embedding_column: embedding
		}) or {
			return error('search: storing the embedding of `${ix.model.type_name}` ${key_text(d.key)}: ${err.msg()}')
		}
	}
}

// fuse returns the keys of a hybrid search's text and semantic rankings,
// each best first, by weighted reciprocal rank fusion: each ranking gives
// the key at rank r, counting from 1, weight / (60 + r), and the keys
// with the highest sums come first, with ties newest key first. It fuses
// the first fused_hits of each ranking, and keeps at most fused_hits.
fn fuse(text []db.Value, semantic []db.Value, text_weight f64, semantic_weight f64) []db.Value {
	mut scores := map[string]f64{}
	mut keys := []db.Value{}
	rankings := [text, semantic]
	weights := [text_weight, semantic_weight]
	for r, ranking in rankings {
		mut seen := map[string]bool{}
		limit := if ranking.len < fused_hits { ranking.len } else { fused_hits }
		for rank, key in ranking[..limit] {
			k := key_text(key)
			if k in seen {
				continue
			}
			seen[k] = true
			if k !in scores {
				keys << key
			}
			scores[k] = scores[k] + weights[r] / f64(rank_constant + rank + 1)
		}
	}
	keys.sort_with_compare(fn [scores] (a &db.Value, b &db.Value) int {
		x := scores[key_text(*a)]
		y := scores[key_text(*b)]
		if x != y {
			return if y < x { -1 } else { 1 }
		}
		return compare_keys(*b, *a)
	})
	return if keys.len > fused_hits { keys[..fused_hits] } else { keys }
}

// compare_keys orders two keys of one model: integers by value, and
// other keys by their text.
fn compare_keys(a db.Value, b db.Value) int {
	x := index_value(a)
	y := index_value(b)
	if x is i64 && y is i64 {
		return if x < y {
			-1
		} else if x > y {
			1
		} else {
			0
		}
	}
	if x is u64 && y is u64 {
		return if x < y {
			-1
		} else if x > y {
			1
		} else {
			0
		}
	}
	p := key_text(a)
	q := key_text(b)
	return if p < q {
		-1
	} else if p > q {
		1
	} else {
		0
	}
}

// semantic makes the search rank the models by meaning, through their
// embeddings' similarity to the terms' embedding, most similar first,
// and returns a new builder. A semantic search doesn't match the text
// fields, so 'pasta recipes' finds a post titled 'How I make carbonara':
//
//	posts := search.query[models.Post](q).semantic().min_similarity(0.5).limit(10).get(r)!
//
// The model needs a search_embedding_dimensions method, and the
// application an Embedder in laravel.Options.search_embedder. On the
// database engine, the matches are the models whose similarity is at
// least min_similarity, 0.4 by default. The search's terminals return an
// error when it also has an order, because similarity is the order.
pub fn (b SearchBuilder[T]) semantic() SearchBuilder[T] {
	return SearchBuilder[T]{
		...b
		mode: .semantic
	}
}

// hybrid makes the search rank the models by both their text and their
// meaning, and returns a new builder. The models that both rankings
// place high come first, and each ranking counts as weights says:
//
//	posts := search.query[models.Post](q).hybrid().weights(1, 2).paginate(r, r.page(15))!
//
// It needs what semantic needs, and its terminals return an error when
// it also has an order. The database engine fuses the first 1,000 text
// matches and the first 1,000 semantic matches, so a hybrid search there
// has at most 1,000 matches, and an engine that keeps an index fuses the
// rankings itself.
pub fn (b SearchBuilder[T]) hybrid() SearchBuilder[T] {
	return SearchBuilder[T]{
		...b
		mode: .hybrid
	}
}

// min_similarity sets the least cosine similarity, from 0 to 1, of a
// semantic search's matches, or of a hybrid search's semantic matches,
// and returns a new builder. It's 0.4 by default on the database engine,
// and an engine that keeps an index applies its own threshold without
// it. The search's terminals return an error when the search isn't
// semantic or hybrid.
pub fn (b SearchBuilder[T]) min_similarity(similarity f64) SearchBuilder[T] {
	return SearchBuilder[T]{
		...b
		min_similarity: similarity
		has_similarity: true
	}
}

// weights sets how much a hybrid search's text ranking and semantic
// ranking count, each a positive number, and returns a new builder. Both
// count as 1 by default, so weights(1, 2) counts the semantic ranking
// twice as much. The search's terminals return an error when the search
// isn't hybrid.
pub fn (b SearchBuilder[T]) weights(text f64, semantic f64) SearchBuilder[T] {
	return SearchBuilder[T]{
		...b
		text_weight:     text
		semantic_weight: semantic
		has_weights:     true
	}
}

// check_mode returns the problems of the search's mode, orders,
// similarity and weights, which must agree, and of a model or an
// application that can't run a semantic or hybrid search.
fn (b SearchBuilder[T]) check_mode(s &Searcher, ix &Indexed, dialect db.Dialect) []string {
	name := match b.mode {
		.text { 'text' }
		.semantic { 'semantic' }
		.hybrid { 'hybrid' }
	}
	model_name := ix.model.type_name
	mut problems := []string{}
	if b.mode == .text {
		if b.has_similarity {
			problems << 'search: min_similarity sets the least similarity of a semantic or hybrid search, but the search of `${model_name}` is a text search; call semantic or hybrid, or remove min_similarity'
		}
		if b.has_weights {
			problems << "search: weights weighs a hybrid search's text and semantic rankings, but the search of `${model_name}` is a text search; call hybrid, or remove weights"
		}
		return problems
	}
	if b.terms.trim_space() == '' {
		problems << 'search: a ${name} search of `${model_name}` compares the meaning of its terms, so it needs terms; run a text search when the terms are empty'
	}
	if b.orders.len > 0 {
		problems << "search: a ${name} search of `${model_name}` ranks its matches by similarity, so it can't also order them by `${b.orders[0].column}`; remove order_by, latest, or oldest, or search with text alone"
	}
	if b.has_similarity && (b.min_similarity < 0 || b.min_similarity > 1) {
		problems << 'search: min_similarity takes a cosine similarity from 0 to 1, but the search of `${model_name}` passed ${go_float(b.min_similarity)}'
	}
	if b.has_weights {
		if b.mode != .hybrid {
			problems << "search: weights weighs a hybrid search's text and semantic rankings, but the search of `${model_name}` is a semantic search; call hybrid in place of semantic, or remove weights"
		} else if b.text_weight <= 0 || b.semantic_weight <= 0 {
			problems << 'search: weights takes positive weights, but the search of `${model_name}` passed ${go_float(b.text_weight)} and ${go_float(b.semantic_weight)}'
		}
	}
	// An engine that keeps an index may embed a model that Laravel
	// doesn't itself, and says so when it can't.
	if !ix.embeds() && s.engine == none {
		problems << "search: a ${name} search of `${model_name}` compares embeddings, but Laravel doesn't embed `${model_name}`; give it a search_embedding_dimensions method that returns your embedding model's dimensions, such as fn (m ${ix.model.short_name}) search_embedding_dimensions() int { return 1536 }, and add a vector column called embedding to its table"
	}
	if s.cfg.embedder == none && !s.discards && (s.engine == none || ix.embeds()) {
		problems << no_embedder(ix, name + ' search').msg()
	}
	if s.engine == none && dialect != .postgres && dialect != .mariadb {
		database := if dialect == .sqlite { 'SQLite' } else { 'MySQL' }
		problems << 'search: the `database` engine runs a ${name} search of `${model_name}` on PostgreSQL with pgvector and on MariaDB 11.7 or later, but the database is ${database}; use one of them, or set SEARCH_ENGINE to an engine that keeps an index'
	}
	return problems
}

// similarity returns the search's least similarity.
fn (b SearchBuilder[T]) similarity() f64 {
	return if b.has_similarity { b.min_similarity } else { default_min_similarity }
}

// weighed returns the hybrid search's text and semantic weights.
fn (b SearchBuilder[T]) weighed() (f64, f64) {
	if !b.has_weights {
		return 1, 1
	}
	return b.text_weight, b.semantic_weight
}

// vector returns the embedding of the search's terms, or none for a text
// search, for a model that Laravel doesn't embed, whose engine embeds
// the terms itself, and on the discard engine, which finds nothing.
fn (b SearchBuilder[T]) vector(ctx context.Context, s &Searcher, ix &Indexed) ![]f32 {
	if b.mode == .text || !ix.embeds() || s.discards {
		return []f32{}
	}
	vectors := s.embed(ctx, ix, [b.terms])!
	return vectors[0].components
}

// semantic_query returns the database engine's semantic search: a query
// of the keys of the rows search_indexed keeps whose embedding is at
// least the search's least similarity to vector, with the search's
// filters, most similar first, and then the key, newest first. The model
// doesn't map its table's embedding column, so the search queries the
// table's rows, and loads the models of the keys it reads.
fn (b SearchBuilder[T]) semantic_query(ix &Indexed, vector []f32) db.Query {
	return b.filtered(ix).select([ix.key.column]).where_vector_similar_to(ix.model.table +
		'.' + embedding_column, vector, b.similarity()).order_by_desc(ix.key_column())
}

// hybrid_keys returns the keys of the database engine's hybrid search,
// best match first: the first fused_hits text matches and the first
// fused_hits semantic matches, fused by their weighted reciprocal ranks,
// at most fused_hits.
fn (b SearchBuilder[T]) hybrid_keys(ctx context.Context, ix &Indexed, vector []f32) ![]db.Value {
	text := b.database(ctx, ix)!.limit(fused_hits).select([ix.key.column]).pluck[db.Value](ctx,
		ix.key.column)!
	semantic := b.semantic_query(ix, vector).limit(fused_hits).pluck[db.Value](ctx, ix.key.column)!
	text_weight, semantic_weight := b.weighed()
	return fuse(text, semantic, text_weight, semantic_weight)
}

// go_float returns f as Go's %v writes it in a message: 1.5, or 2 for a
// whole number.
fn go_float(f f64) string {
	if f == f64(i64(f)) && f < 1e15 && f > -1e15 {
		return i64(f).str()
	}
	return f.str()
}
