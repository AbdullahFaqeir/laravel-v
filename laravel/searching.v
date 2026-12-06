module laravel

import laravel.config
import laravel.search
import laravel.search.meilisearch
import laravel.search.turbopuffer
import laravel.search.typesense

// new_searcher builds the application's searcher from SEARCH_ENGINE and
// the searchable models, with Laravel's engines, the packages' and the
// application's, which replace Laravel's of the same name, and returns
// an error with what is wrong with it, a problem a line.
fn new_searcher(cfg &config.Config, packages map[string]search.Engine, opts Options) !&search.Searcher {
	mut engines := map[string]search.Engine{}
	engines['discard'] = search.DiscardEngine{}
	engines['meilisearch'] = meilisearch.new(cfg.search.meilisearch)
	engines['turbopuffer'] = turbopuffer.new(cfg.search.turbopuffer)
	engines['typesense'] = typesense.new(cfg.search.typesense)
	for name, engine in packages {
		engines[name] = engine
	}
	for name, engine in opts.search_engines {
		engines[name] = engine
	}
	return search.new(
		models:       opts.searchable
		engine:       cfg.search.engine
		engines:      engines
		prefix:       cfg.search.prefix
		queue:        cfg.search.queue
		debounce_for: cfg.search.debounce_for
		max_wait:     cfg.search.max_wait
		embedder:     opts.search_embedder
	)
}
