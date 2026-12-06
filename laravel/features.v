module laravel

import context
import laravel.config
import laravel.console
import laravel.db
import laravel.feature

// app_features returns the application's features, in its own store or
// else the one FEATURE_STORE names, which may be a package's, with the
// problems found.
fn app_features(cfg &config.Config, settings db.Settings, flags []feature.Definition, packages map[string]feature.Store, own ?feature.Store) (&feature.Features, []string) {
	has_db := settings.connections.len > 0
	name := cfg.features.store
	mut problems := []string{}
	if cfg.features.connection != '' && cfg.features.connection !in settings.connections {
		problems << 'laravel: DB_FEATURE_CONNECTION is set to "${cfg.features.connection}", which isn\'t a connection in config.database.connections'
	}
	mut store := feature.Store(feature.new_memory_store())
	if s := own {
		store = s
	} else if s := packages[name] {
		store = s
	} else if name == 'memory' || (name == '' && !has_db) {
		store = feature.new_memory_store()
	} else if name == 'database' && !has_db {
		problems << 'laravel: FEATURE_STORE is set to database, but the application has no database: set DATABASE_URL'
	} else if name == 'database' || name == '' {
		store = feature.new_database_store(cfg.features.connection, cfg.features.table)
	} else {
		mut names := ['database', 'memory']
		mut theirs := packages.keys()
		theirs.sort()
		names << theirs
		listed := names[..names.len - 1].join(', ') + ', or ' + names.last()
		problems << 'laravel: FEATURE_STORE is set to "${name}", which isn\'t a feature store: use ${listed}, or set Options.feature_store to a store of your own'
	}
	features, flag_problems := feature.new(store, flags)
	problems << flag_problems
	return features, problems
}

// purge_features deletes stored feature values: of the features named, or
// of every stored one, but those --except names, and with
// --except-defined, those the application defines.
fn (a &Application) purge_features(ctx context.Context, mut c console.Console) ! {
	f := feature.features_of(ctx) or { return error('the application has no features') }
	mut store := f.store()
	mut stored := store.names(ctx)!
	stored.sort()
	stored = compact(stored)
	except := c.option('except', '').split(',').map(it.trim_space()).filter(it != '')
	except_defined := c.has_option('except-defined')

	mut names := stored.clone()
	if c.args.len > 0 {
		names = []string{}
		mut asked := c.args.clone()
		asked.sort()
		for name in compact(asked) {
			if _ := feature.find(ctx, name) {
				names << name
				continue
			}
			if name in stored {
				names << name
				continue
			}
			similar := similar_feature(ctx, name)
			if similar != '' {
				c.warn("Feature `${name}` isn't defined or stored. Did you mean `${similar}`?")
			} else {
				c.warn("Feature `${name}` isn't defined or stored.")
			}
		}
	}
	names = names.filter(fn [ctx, except, except_defined] (name string) bool {
		if name in except {
			return false
		}
		if except_defined {
			if _ := feature.find(ctx, name) {
				return false
			}
		}
		return true
	})
	if names.len == 0 {
		c.info('No features to purge.')
		return
	}
	store.purge(ctx, names)!
	if f.store() is feature.MemoryStore {
		store_name := if a.app.config.features.store == '' { 'memory' } else { a.app.config.features.store }
		c.warn('Feature store `${store_name}` only reaches this process, so other processes keep their values.')
	}
	if names.len == 1 {
		c.success('Feature `${names[0]}` purged.')
	} else {
		c.success('${names.len} features purged.')
	}
}

// compact drops the repeats from a sorted list.
fn compact(sorted []string) []string {
	mut out := []string{}
	for name in sorted {
		if out.len == 0 || out.last() != name {
			out << name
		}
	}
	return out
}

// similar_feature returns the defined feature whose name differs from name
// only in its hyphens and underscores, such as new-api for new_api.
fn similar_feature(ctx context.Context, name string) string {
	unify := fn (n string) string {
		return n.replace('-', '_')
	}
	for flag in feature.defined(ctx) {
		if flag.name() != name && unify(flag.name()) == unify(name) {
			return flag.name()
		}
	}
	return ''
}
