module search

import context
import time
import laravel.date as civil
import laravel.db
import laravel.jinja
import laravel.numeric

// Engine stores the documents of searchable models and answers searches
// with their keys. It never sees a model or a query: Laravel turns each
// search into a SearchRequest and loads the models of the SearchHits the
// engine returns.
//
// Laravel ships the meilisearch, typesense, turbopuffer and discard
// engines, and searches the database without an Engine. Register another
// engine by name in laravel.Options.search_engines, and select it with
// SEARCH_ENGINE. An Engine is safe for concurrent use.
pub interface Engine {
	// upsert stores documents in the index, replacing the documents with
	// their keys. An engine that creates indexes on demand creates a
	// missing index first.
	upsert(ctx context.Context, index &SearchIndex, documents []SearchDocument) !
	// delete removes the documents with keys, each as documents hold it
	// under the key's column, such as an i64 or a string. Keys the index
	// doesn't hold, and a missing index, are ignored.
	delete(ctx context.Context, index &SearchIndex, keys []db.Value) !
	// search returns the keys of the documents that match request, in the
	// engine's order. A missing index has no hits. An engine that can't
	// run the request's mode returns an error that says so.
	search(ctx context.Context, index &SearchIndex, request SearchRequest) !SearchHits
	// flush removes every document from the index. A missing index isn't
	// an error.
	flush(ctx context.Context, index &SearchIndex) !
	// sync_index creates the index when it's missing and sends the
	// settings the index's fields derive, such as which fields are
	// filterable.
	sync_index(ctx context.Context, index &SearchIndex) !
	// delete_index deletes the index called name, with its documents and
	// settings, and reports whether it existed. A missing index isn't an
	// error.
	delete_index(ctx context.Context, name string) !bool
}

// SearchIndex is what a searchable model's search attributes declare:
// the index's name, the model's key, and the fields its documents hold.
pub struct SearchIndex {
pub:
	// name is the index's name, after SEARCH_PREFIX, such as posts.
	name string
	// model is the model's type name, such as models.Post.
	model string
	// key is the model's key, which every document holds under its
	// column.
	key SearchField
	// fields are the marked fields, in the order the struct declares
	// them: the model's, or its document struct's when it has a
	// search_document method. The key is among them only when it's
	// marked.
	fields []SearchField
	// dimensions is the number of components of the model's embeddings,
	// from its search_embedding_dimensions method, or 0 when Laravel
	// doesn't embed the model. Documents hold the embedding under
	// embedding_column, or null when the row has no text to embed.
	dimensions int
}

// embedding_column is the column that holds a model's embedding: the
// table's vector column on the database engine, and the documents'
// attribute on the others.
pub const embedding_column = 'embedding'

// SearchField is a marked field of a model or a document struct.
pub struct SearchField {
pub:
	// column names the field in documents, filters and orders. It's the
	// model's column, and for a document struct, the column a model
	// field of the same name would have.
	column string
	// kind is the kind of value documents hold for the field.
	kind FieldKind
	// optional reports whether the field is an option, which documents
	// hold as null when it's none.
	optional bool
	// matching is how the terms match the field, or .no_match for a
	// field that's only filtered or sorted by.
	matching MatchKind
	// weight ranks matches in the field above matches in lighter fields.
	// It's 1 unless the attribute sets it.
	weight int = 1
	// filter and sort report whether searches may filter and sort by the
	// field.
	filter bool
	sort   bool
	// unsigned reports whether an integer field holds an unsigned
	// integer, which a key the engine found is read back as.
	unsigned bool
}

// FieldKind is the kind of value a SearchField holds in documents.
pub enum FieldKind {
	// text is a string, which a string field or a field stored as text,
	// such as a UUID, holds.
	text
	// integer is an integer, which integer fields hold, and time.Time
	// fields hold as Unix seconds.
	integer
	// float is a floating-point number.
	float
	// boolean is true or false.
	boolean
}

// MatchKind is how a search's terms match a text field.
pub enum MatchKind {
	// no_match is a field that the terms don't match, such as a filter.
	no_match
	// contains matches the terms anywhere in the field, marked text.
	contains
	// prefix matches the terms at the start of the field, marked prefix.
	prefix
	// full_text matches the field's words, marked fulltext.
	full_text
}

// field returns the marked field or the key whose column is column.
pub fn (ix &SearchIndex) field(column string) ?SearchField {
	for f in ix.fields {
		if f.column == column {
			return f
		}
	}
	if column == ix.key.column {
		return ix.key
	}
	return none
}

// text returns the fields that the terms match word by word: those
// marked text, prefix or fulltext.
pub fn (ix &SearchIndex) text() []SearchField {
	return ix.fields.filter(it.matching != .no_match)
}

// SearchDocument is a model as an index stores it.
pub struct SearchDocument {
pub:
	// key is the model's key, as documents hold it: an i64, a u64 or a
	// string.
	key db.Value
pub mut:
	// values holds the key and each marked field under its column. Text
	// is a string, integers and times are i64 or u64, floats are f64,
	// booleans are bool, an embedding is a db.Vector, and a field that's
	// none, or a row without an embedding, is db.null.
	values map[string]db.Value
}

// SearchOrder sorts the documents by a column.
pub struct SearchOrder {
pub:
	column string
	desc   bool
}

// Ranking is how a search ranks its matches.
pub enum Ranking {
	// text ranks the documents whose text fields match the terms.
	text
	// semantic ranks the documents by the cosine similarity of their
	// embedding to the terms' embedding, most similar first, without
	// matching their text.
	semantic
	// hybrid fuses the text ranking and the semantic ranking.
	hybrid
}

// SearchRequest is what a search asks an engine.
pub struct SearchRequest {
pub:
	// terms are the search's terms, or '' for a search that lists every
	// document that passes the filters. A semantic or hybrid search has
	// terms.
	terms string
	// mode is how the search ranks its matches. Semantic and hybrid
	// searches have no orders.
	mode Ranking
	// vector is the terms' embedding, from the application's embedder,
	// for a semantic or hybrid search of a model that Laravel embeds.
	// It's empty for another model, whose engine embeds the terms
	// itself, or returns an error that says how to embed them.
	vector []f32
	// min_similarity is the least cosine similarity, from 0 to 1, of a
	// semantic or hybrid search's matches, or none when the search
	// didn't set one, so the engine applies its own.
	min_similarity ?f64
	// text_weight and semantic_weight weigh a hybrid search's text and
	// semantic rankings, each positive.
	text_weight     f64
	semantic_weight f64
	// filters keep the documents that pass every filter. Their values
	// are in the form documents hold, such as a time as Unix seconds.
	filters []SearchFilter
	// orders sort the matches in place of relevance. Without any, the
	// engine orders by relevance.
	orders []SearchOrder
	// offset skips the first matches, and limit, which is positive,
	// keeps at most that many.
	offset int
	limit  int
	// count reports whether the search needs SearchHits.total, as
	// paginate does. An engine that counts with a request of its own may
	// skip it otherwise.
	count bool
	// options are the engine's own parameters from SearchBuilder.options,
	// which the engine merges into its request, replacing its own.
	options map[string]jinja.Value
}

// SearchHits are what an engine found.
pub struct SearchHits {
pub:
	// keys are the keys of the matching documents in the engine's order,
	// as text, such as '1042'. Laravel converts them to the model's key
	// type.
	keys []string
	// total is the number of documents that match in all, when
	// SearchRequest.count asks for it.
	total int
	// raw is the engine's response, which SearchBuilder.raw returns, or
	// jinja.none_value when the index is missing.
	raw jinja.Value = jinja.none_value
}

// index_value returns v as an index stores it: a time as Unix seconds,
// an integer as an i64 or u64, a float as an f64, a date or a decimal as
// its text, a string, a bool or a vector as itself, and anything else,
// such as null, as db.null.
pub fn index_value(v db.Value) db.Value {
	return match v {
		time.Time { db.Value(v.unix()) }
		int { db.Value(i64(v)) }
		i64, u64, f64, bool, string, db.Vector { v }
		civil.Date { db.Value(v.str()) }
		numeric.Decimal { db.Value(v.str()) }
		else { db.null }
	}
}

// key_text returns a key as text, so keys that an index holds alike,
// such as an int and an i64, compare equal: 42, or the string itself.
pub fn key_text(key db.Value) string {
	return match key {
		int { key.str() }
		i64 { key.str() }
		u64 { key.str() }
		f64 { key.str() }
		bool { key.str() }
		string { key }
		time.Time, civil.Date, numeric.Decimal { key_text(index_value(key)) }
		else { '' }
	}
}
