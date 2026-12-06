// Module redis connects an application to Redis: each connection in
// config.redis.connections is a client, made on its first use, which the
// cache, sessions and queues share with the application's own code:
//
//	views := redis.from(r).incr(r, 'views')!
//	redis.connection(ctx, 'cache').set(ctx, 'theme', 'dark', time.minute)!
module redis

import context
import sync
import laravel.config

// Connections are an application's Redis connections, by name. A client
// is made the first time a connection is used, so an application that
// doesn't use Redis connects to none.
@[heap]
pub struct Connections {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	servers  map[string]config.RedisConnection
	clients  map[string]&Client
	replaced []&Client
}

// new returns the connections cfg describes.
pub fn new(cfg config.Redis) &Connections {
	return &Connections{
		servers: cfg.connections.clone()
	}
}

// client returns the client of the connection called name, making it on
// first use.
pub fn (mut c Connections) client(name string) !&Client {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if found := c.clients[name] {
		return found
	}
	server := c.servers[name] or {
		mut names := c.servers.keys()
		names.sort()
		return error('redis: there is no connection named ${go_quote(name)} in config.redis.connections, which has ${names.join(', ')}')
	}
	client := new_client_for(server) or {
		return error('redis: the connection ${name}: ${err.msg()}')
	}
	c.clients[name] = client
	return client
}

// add adds a connection, or changes one; a client of its old settings
// keeps working until the connections close. Adding the settings a
// connection has already keeps its client.
pub fn (mut c Connections) add(name string, server config.RedisConnection) {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	if current := c.servers[name] {
		if same_server(current, server) {
			return
		}
	}
	if client := c.clients[name] {
		c.replaced << client
		c.clients.delete(name)
	}
	c.servers[name] = server
}

// remove removes a connection and closes its client.
pub fn (mut c Connections) remove(name string) ! {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	c.servers.delete(name)
	mut client := c.clients[name] or { return }
	c.clients.delete(name)
	client.close()!
}

// has reports whether there's a connection called name.
pub fn (mut c Connections) has(name string) bool {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return name in c.servers
}

// close closes every client the connections made.
pub fn (mut c Connections) close() ! {
	c.mu.lock()
	mut all := c.clients.values()
	all << c.replaced
	c.clients.clear()
	c.replaced.clear()
	c.mu.unlock()
	for mut client in all {
		client.close() or {}
	}
}

fn same_server(a config.RedisConnection, b config.RedisConnection) bool {
	return a.url == b.url && a.db == b.db && a.cluster == b.cluster
}

// new_client_for makes the client of a connection's settings: one server,
// whose database is the URL's or the setting's, or a cluster's nodes.
fn new_client_for(server config.RedisConnection) !&Client {
	if server.cluster.len == 0 {
		mut opts := parse_url(server.url)!
		if !url_names_db(server.url) {
			opts = Options{
				...opts
				db: server.db
			}
		}
		return new_client(opts)
	}
	if server.url != '' {
		return error("it sets both url and cluster: set one")
	}
	if server.db != 0 {
		return error("it's a cluster with db ${server.db}, but a cluster has only database 0")
	}
	mut seeds := []Options{}
	for node in server.cluster {
		seeds << parse_cluster_url(node)!
	}
	return new_cluster_client(seeds)
}

// url_names_db reports whether a URL selects a database itself, in its
// path or its db option, as go-redis reads it.
fn url_names_db(raw string) bool {
	query := raw.all_after('?')
	if raw.contains('?') && (query.starts_with('db=') || query.contains('&db=')) {
		return true
	}
	if raw.starts_with('unix:') {
		return false
	}
	rest := raw.all_after('://').all_before('?').all_before('#')
	path := if rest.contains('/') { rest.all_after('/') } else { '' }
	return path.trim('/') != ''
}

const connections_key = 'laravel.redis.connections'

// with_connections returns a copy of ctx that carries the application's
// connections. Laravel calls it when it builds the application.
pub fn with_connections(ctx context.Context, connections &Connections) context.Context {
	return context.with_value(ctx, connections_key, context.Any(connections))
}

fn manager_of(ctx context.Context, function string) &Connections {
	if value := ctx.value(connections_key) {
		if value is &Connections {
			return value
		}
	}
	panic(function +
		" needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
}

// manager returns the application's connections, to add or remove one at
// run time, such as a tenant's.
pub fn manager(ctx context.Context) &Connections {
	return manager_of(ctx, 'redis.manager')
}

// from returns the client of the default connection. It panics when ctx
// carries no application, or the connection can't be made.
pub fn from(ctx context.Context) &Client {
	return client_of(ctx, 'redis.from', 'default')
}

// connection returns the client of the connection called name. It panics
// when ctx carries no application, there's no such connection, or it
// can't be made.
pub fn connection(ctx context.Context, name string) &Client {
	return client_of(ctx, 'redis.connection', name)
}

fn client_of(ctx context.Context, function string, name string) &Client {
	mut connections := manager_of(ctx, function)
	return connections.client(name) or { panic(err.msg()) }
}
