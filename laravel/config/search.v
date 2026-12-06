module config

import time

// Search holds the settings of model search, which module search reads.
pub struct Search {
pub mut:
	// engine names the engine that answers searches, read from
	// SEARCH_ENGINE: database, the default, which searches each model's
	// table directly; meilisearch, typesense or turbopuffer; discard,
	// which keeps nothing; or an engine in laravel.Options.search_engines.
	engine string = 'database'
	// prefix is prepended to every index name, read from SEARCH_PREFIX,
	// so applications that share a search service don't share indexes.
	prefix string
	// queue syncs indexes with queued jobs instead of during the request
	// that writes the model, read from SEARCH_QUEUE.
	queue bool
	// debounce_for is how long a queued sync of one row waits for more
	// writes to the row before it runs. It defaults to 5 seconds.
	debounce_for time.Duration = 5 * time.second
	// max_wait is the longest a queued sync of one row waits while writes
	// to the row keep arriving. It defaults to 1 minute.
	max_wait time.Duration = time.minute
	// meilisearch configures the meilisearch engine.
	meilisearch Meilisearch
	// typesense configures the typesense engine.
	typesense Typesense
	// turbopuffer configures the turbopuffer engine.
	turbopuffer Turbopuffer
}

// Meilisearch holds the settings of the meilisearch search engine.
pub struct Meilisearch {
pub mut:
	// host is the server's URL, read from MEILISEARCH_HOST. It defaults to
	// http://localhost:7700.
	host string = 'http://localhost:7700'
	// key is the API key, read from MEILISEARCH_KEY. A server without a
	// master key needs none.
	key string
	// embedder is the embedder that embeds the documents and the terms of
	// semantic and hybrid searches of models that Laravel doesn't embed: a
	// HuggingFaceEmbedder or an OpenAIEmbedder, which search:index sets up
	// in each index's settings, or a NamedEmbedder that the application
	// set up itself. It's NoMeilisearchEmbedder without one.
	//
	// MEILISEARCH_EMBEDDING_SOURCE, huggingFace or openAi, selects the
	// first two, with the model that MEILISEARCH_EMBEDDING_MODEL names
	// and, for OpenAI, the key that MEILISEARCH_EMBEDDING_API_KEY holds,
	// which are both required. MEILISEARCH_EMBEDDER names the third.
	// Setting both MEILISEARCH_EMBEDDER and MEILISEARCH_EMBEDDING_SOURCE
	// is an error.
	embedder MeilisearchEmbedder = NoMeilisearchEmbedder{}
}

// MeilisearchEmbedder is an embedder that Meilisearch embeds with: a
// HuggingFaceEmbedder, an OpenAIEmbedder or a NamedEmbedder, or none.
// The Go port's is an interface whose nil is none.
pub type MeilisearchEmbedder = HuggingFaceEmbedder
	| NamedEmbedder
	| NoMeilisearchEmbedder
	| OpenAIEmbedder

// NoMeilisearchEmbedder is the absence of a Meilisearch embedder.
pub struct NoMeilisearchEmbedder {}

// HuggingFaceEmbedder embeds with a Hugging Face model that Meilisearch
// downloads and runs itself, such as BAAI/bge-small-en-v1.5.
pub struct HuggingFaceEmbedder {
pub:
	// model is the model's name on Hugging Face, which decides the
	// embeddings' dimensions.
	model string
}

// OpenAIEmbedder embeds with an OpenAI model, which Meilisearch calls
// with the API key.
pub struct OpenAIEmbedder {
pub:
	// model is the model's name, such as text-embedding-3-small, which
	// decides the embeddings' dimensions and cost.
	model string
	// api_key is the OpenAI API key that Meilisearch calls OpenAI with.
	api_key string
}

// NamedEmbedder is an embedder that the application set up in each
// index's settings itself, which Laravel uses by its name and leaves as
// it is.
pub struct NamedEmbedder {
pub:
	name string
}

// meilisearch_embedder_from_env reads the Meilisearch embedder, and
// records a problem when both kinds of variable are set.
fn meilisearch_embedder_from_env(mut env Env) MeilisearchEmbedder {
	name := env.string('MEILISEARCH_EMBEDDER', '')
	source := env.value('MEILISEARCH_EMBEDDING_SOURCE', '', fn (value string) !string {
		if value != 'huggingFace' && value != 'openAi' {
			return error("isn't an embedding source: use huggingFace or openAi")
		}
		return value
	})
	model := env.string('MEILISEARCH_EMBEDDING_MODEL', '')
	api_key := env.string('MEILISEARCH_EMBEDDING_API_KEY', '')
	if name != '' && source != '' {
		env.record('MEILISEARCH_EMBEDDING_SOURCE', "config: MEILISEARCH_EMBEDDER and MEILISEARCH_EMBEDDING_SOURCE are both set, but Meilisearch embeds with one embedder: set MEILISEARCH_EMBEDDER to use an embedder you set up in each index's settings, or MEILISEARCH_EMBEDDING_SOURCE to have search:index set one up")
	} else if name != '' {
		return NamedEmbedder{
			name: name
		}
	} else if source != '' && model == '' {
		example := if source == 'huggingFace' { 'BAAI/bge-small-en-v1.5' } else { 'text-embedding-3-small' }
		env.record('MEILISEARCH_EMBEDDING_MODEL', 'config: MEILISEARCH_EMBEDDING_SOURCE is set to "${source}", but MEILISEARCH_EMBEDDING_MODEL isn\'t set: name the model to embed with, such as ${example}')
	} else if source == 'huggingFace' {
		return HuggingFaceEmbedder{
			model: model
		}
	} else if source == 'openAi' && api_key == '' {
		env.record('MEILISEARCH_EMBEDDING_API_KEY', 'config: MEILISEARCH_EMBEDDING_SOURCE is set to "openAi", but MEILISEARCH_EMBEDDING_API_KEY isn\'t set: set it to the OpenAI API key that Meilisearch embeds with')
	} else if source == 'openAi' {
		return OpenAIEmbedder{
			model:   model
			api_key: api_key
		}
	}
	return NoMeilisearchEmbedder{}
}

// Typesense holds the settings of the typesense search engine.
pub struct Typesense {
pub mut:
	// host is the server's host name, read from TYPESENSE_HOST. It
	// defaults to localhost.
	host string = 'localhost'
	// port is the server's port, read from TYPESENSE_PORT. It defaults to
	// 8108.
	port int = 8108
	// protocol is http or https, read from TYPESENSE_PROTOCOL. It defaults
	// to http.
	protocol string = 'http'
	// api_key is the API key, read from TYPESENSE_API_KEY.
	api_key string
	// embedding_model names a model that Typesense embeds with, read from
	// TYPESENSE_EMBEDDING_MODEL, such as ts/all-MiniLM-L12-v2. Collections
	// of models that Laravel doesn't embed then hold an embedding of their
	// text fields, which semantic and hybrid searches compare.
	embedding_model string
}

// Turbopuffer holds the settings of the turbopuffer search engine.
pub struct Turbopuffer {
pub mut:
	// api_key is the API key, read from TURBOPUFFER_API_KEY.
	api_key string
	// region is the region of the key's organization, read from
	// TURBOPUFFER_REGION. It defaults to gcp-us-central1.
	region string = 'gcp-us-central1'
	// embedding_model names a model that Turbopuffer embeds with, read
	// from TURBOPUFFER_EMBEDDING_MODEL. Namespaces of models that Laravel
	// doesn't embed then hold an embedding of their text fields, which
	// semantic and hybrid searches compare.
	embedding_model string
}

fn search_from_env(mut env Env) Search {
	return Search{
		engine:       env.string('SEARCH_ENGINE', 'database').to_lower()
		prefix:       env.string('SEARCH_PREFIX', '')
		queue:        env.bool('SEARCH_QUEUE', false)
		debounce_for: 5 * time.second
		max_wait:     time.minute
		meilisearch:  Meilisearch{
			host:     env.string('MEILISEARCH_HOST', 'http://localhost:7700')
			key:      env.string('MEILISEARCH_KEY', '')
			embedder: meilisearch_embedder_from_env(mut env)
		}
		typesense:    Typesense{
			host:            env.string('TYPESENSE_HOST', 'localhost')
			port:            env.int('TYPESENSE_PORT', 8108)
			protocol:        env.string('TYPESENSE_PROTOCOL', 'http')
			api_key:         env.string('TYPESENSE_API_KEY', '')
			embedding_model: env.string('TYPESENSE_EMBEDDING_MODEL', '')
		}
		turbopuffer:  Turbopuffer{
			api_key:         env.string('TURBOPUFFER_API_KEY', '')
			region:          env.string('TURBOPUFFER_REGION', 'gcp-us-central1')
			embedding_model: env.string('TURBOPUFFER_EMBEDDING_MODEL', '')
		}
	}
}
