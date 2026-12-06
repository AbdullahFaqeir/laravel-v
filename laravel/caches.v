module laravel

import sync
import laravel.cache
import laravel.config
import laravel.db
import laravel.redis

// app_caches returns the application's caches: its own store, or else the
// store CACHE_STORE names, which may be one of packages, and the stores
// cache.use opens by name. It returns the problems it finds, for startup.
fn app_caches(cfg &config.Config, settings db.Settings, connections &redis.Connections, packages map[string]cache.Store, own ?cache.Store) (&cache.Caches, []string) {
	mut problems := []string{}
	if cfg.cache.connection != '' && cfg.cache.connection !in settings.connections {
		problems << 'laravel: DB_CACHE_CONNECTION is set to "${cfg.cache.connection}", which isn\'t a connection in config.database.connections'
	}
	if cfg.cache.lock_connection != '' && cfg.cache.lock_connection !in settings.connections {
		problems << 'laravel: DB_CACHE_LOCK_CONNECTION is set to "${cfg.cache.lock_connection}", which isn\'t a connection in config.database.connections'
	}
	mut stores := &CacheStores{
		cfg:         cfg
		has_db:      settings.connections.len > 0
		redis:       connections
		packages:    packages
		opened:      map[string]&cache.Cache{}
		mu:          sync.new_mutex()
	}
	mut default_cache := &cache.Cache(unsafe { nil })
	if store := own {
		default_cache = cache.new(store, cfg.cache.prefix)
	} else {
		store := stores.open(cfg.cache.store, 'CACHE_STORE is set to') or {
			problems << err.msg()
			cache.Store(cache.DiscardStore{})
		}
		default_cache = cache.new(store, cfg.cache.prefix)
	}
	mut s := stores
	s.opened[cfg.cache.store] = default_cache
	return &cache.Caches{
		default_cache: default_cache
		named:         fn [mut s] (name string) !&cache.Cache {
			return s.named(name)
		}
		opened:        fn [mut s] () []&cache.Cache {
			return s.all()
		}
	}, problems
}

// CacheStores opens the application's cache stores by name, each once.
@[heap]
struct CacheStores {
	cfg      &config.Config = unsafe { nil }
	has_db   bool
	packages map[string]cache.Store
	redis    &redis.Connections = unsafe { nil }
mut:
	mu     &sync.Mutex = sync.new_mutex()
	opened map[string]&cache.Cache
}

fn (mut s CacheStores) named(name string) !&cache.Cache {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if c := s.opened[name] {
		return c
	}
	store := s.open(name, 'cache.use is given')!
	c := cache.new(store, s.cfg.cache.prefix)
	s.opened[name] = c
	return c
}

fn (mut s CacheStores) all() []&cache.Cache {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.opened.values()
}

// open returns the store called name. setting says where the name came
// from, such as "CACHE_STORE is set to", for the error.
fn (s &CacheStores) open(name string, setting string) !cache.Store {
	if store := s.packages[name] {
		return store
	}
	return match name {
		'memory' {
			cache.Store(cache.new_memory_store())
		}
		'database' {
			if !s.has_db {
				return error('laravel: ${setting} database, but the application has no database: set DATABASE_URL')
			}
			lock_connection := if s.cfg.cache.lock_connection != '' {
				s.cfg.cache.lock_connection
			} else {
				s.cfg.cache.connection
			}
			cache.Store(cache.new_database_store(s.cfg.cache.connection, s.cfg.cache.table,
				lock_connection, s.cfg.cache.lock_table))
		}
		'redis' {
			s.redis_store(setting)!
		}
		'failover' {
			s.failover(setting)!
		}
		'discard' {
			cache.Store(cache.DiscardStore{})
		}
		else {
			return s.unknown(name, setting)
		}
	}
}

// redis_store returns the store that keeps values in REDIS_CACHE_CONNECTION
// and locks in REDIS_CACHE_LOCK_CONNECTION.
fn (s &CacheStores) redis_store(setting string) !cache.Store {
	mut connections := s.redis
	values := connections.client(s.cfg.cache.redis_connection) or {
		return error("laravel: ${setting} redis, but REDIS_CACHE_CONNECTION or REDIS_CACHE_LOCK_CONNECTION can't be used: ${err.msg()}")
	}
	locks := connections.client(s.cfg.cache.redis_lock_connection) or {
		return error("laravel: ${setting} redis, but REDIS_CACHE_CONNECTION or REDIS_CACHE_LOCK_CONNECTION can't be used: ${err.msg()}")
	}
	return cache.Store(redis.new_cache_store(values, locks))
}

// failover returns the store that tries each store CACHE_FAILOVER_STORES
// lists in turn.
fn (s &CacheStores) failover(setting string) !cache.Store {
	if s.cfg.cache.failover_stores.len == 0 {
		return error('laravel: ${setting} failover, but config.cache.failover_stores lists no stores')
	}
	listed := 'CACHE_FAILOVER_STORES lists'
	mut stores := []cache.Store{}
	mut errs := []string{}
	for name in s.cfg.cache.failover_stores {
		if name == 'failover' {
			errs << s.unknown(name, listed).msg()
			continue
		}
		stores << s.open(name, listed) or {
			errs << err.msg()
			continue
		}
	}
	if errs.len > 0 {
		return error(errs.join('\n'))
	}
	return cache.Store(cache.new_failover_store(...stores))
}

fn (s &CacheStores) unknown(name string, setting string) IError {
	mut names := ['memory', 'database', 'redis', 'failover', 'discard']
	mut own := s.packages.keys()
	own.sort()
	names << own
	listed := if names.len == 1 { names[0] } else { names[..names.len - 1].join(', ') + ', or ' + names.last() }
	return error('laravel: ${setting} "${name}", which isn\'t a cache store: use ${listed}, or set Options.cache to a store of your own')
}
