module config

// Redis holds the application's Redis connections by name.
pub struct Redis {
pub mut:
	// connections are the Redis servers by name: default, from REDIS_URL
	// (redis://127.0.0.1:6379 by default) and REDIS_DB, and cache, on the
	// same server in REDIS_CACHE_DB (1 by default).
	connections map[string]RedisConnection
}

// RedisConnection is one Redis server, or one cluster.
pub struct RedisConnection {
pub mut:
	// url is the server's URL, such as redis://:secret@127.0.0.1:6379,
	// rediss:// for TLS, or unix:///run/redis.sock.
	url string
	// db is the database the connection selects, unless the URL names one.
	db int
	// cluster lists URLs of a cluster's nodes, in place of url; the client
	// finds the rest.
	cluster []string
}

fn redis_from_env(mut env Env) Redis {
	url := env.string('REDIS_URL', 'redis://127.0.0.1:6379')
	return Redis{
		connections: {
			'default': RedisConnection{
				url: url
				db:  env.int('REDIS_DB', 0)
			}
			'cache':   RedisConnection{
				url: url
				db:  env.int('REDIS_CACHE_DB', 1)
			}
		}
	}
}
