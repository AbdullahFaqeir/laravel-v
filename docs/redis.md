# Redis

- [Introduction](#introduction)
- [Configuration](#configuration)
    - [Clusters](#clusters)
- [Interacting With Redis](#interacting-with-redis)
    - [Pipelining and Transactions](#pipelining-and-transactions)
- [Pub / Sub](#pub--sub)
- [Redis as a Cache, Session Store and Queue](#redis-as-a-cache-session-store-and-queue)

<a name="introduction"></a>
## Introduction

[Redis](https://redis.io) is an advanced key-value store. `laravel.redis`
is the framework's own Redis client: RESP over TCP, a Unix socket or TLS,
with clusters, scripts, pipelines, transactions and pub/sub.

<a name="configuration"></a>
## Configuration

Connections live in `config.redis.connections`. Two come from the
environment:

| Connection | From |
| --- | --- |
| `default` | `REDIS_URL` (`redis://127.0.0.1:6379`) with `REDIS_DB` (`0`) |
| `cache` | `REDIS_URL` with `REDIS_CACHE_DB` (`1`), so flushing the cache leaves the rest |

URLs are read as go-redis reads them: `redis://`, `rediss://` for TLS,
`unix://`, a database in the path or `?db=`, and timeouts in the query.
Each connection's client is made on first use, shared by handlers,
commands, jobs and tests, and closed with the application. Add one at
run time with `redis.manager(ctx).add(name, config.RedisConnection{url:
url})`.

<a name="clusters"></a>
### Clusters

A connection can be a cluster: the client learns the slots from
`CLUSTER SLOTS`, routes each command by its key's slot (hash tags
included) and follows `MOVED` and `ASK`.

<a name="interacting-with-redis"></a>
## Interacting With Redis

```v
mut client := redis.from(r) // the default connection
client.set(r, 'theme', 'dark', time.minute)!
theme := client.get(r, 'theme')!
views := client.incr(r, 'views')!

mut cache_client := redis.connection(r, 'cache')
```

The client has typed methods for the common commands: strings
(`get`, `set`, `incr`, `del`, `expire`...), hashes (`hset`, `hget`,
`hget_all`...), lists (`lpush`, `rpush`, `lrange`, `blpop`...), sets
(`sadd`, `smembers`...) and sorted sets (`zadd`, `zrange`,
`zrange_by_score`...). `do` runs any other command:

```v
reply := client.do(r, 'HSET', 'user:1', 'name', 'Taylor')!
```

Commands are traced as spans named for the command, with the server and
database.

<a name="pipelining-and-transactions"></a>
### Pipelining and Transactions

```v
replies := client.pipeline(r, [['GET', 'a'], ['GET', 'b']])!
results := client.tx(r, [['INCR', 'a'], ['INCR', 'b']])! // MULTI ... EXEC
```

<a name="pub--sub"></a>
## Pub / Sub

```v
client.publish(r, 'orders', '{"id": 42}')!

mut sub := client.subscribe(ctx, 'orders')
for {
	message := <-sub.channel()
	println(message.payload)
}
```

A subscription runs on a connection of its own, and connects and
subscribes again when the connection is lost. `psubscribe` subscribes to
patterns.

<a name="redis-as-a-cache-session-store-and-queue"></a>
## Redis as a Cache, Session Store and Queue

- `CACHE_STORE=redis` keeps values in the `cache` connection
  (`REDIS_CACHE_CONNECTION`) and locks in `default`
  (`REDIS_CACHE_LOCK_CONNECTION`), so a flush keeps the locks.
- `SESSION_DRIVER=redis` keeps sessions on the connection
  `SESSION_CONNECTION` names.
- `QUEUE_CONNECTION=redis` keeps each queue's jobs under one hash tag,
  on `REDIS_QUEUE_CONNECTION`, and a worker can wait on Redis for a job.
