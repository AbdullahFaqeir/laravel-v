module laravel

import context
import laravel.cache
import laravel.feature
import laravel.foundation
import laravel.config
import laravel.db
import laravel.event
import laravel.log
import laravel.queue
import laravel.queue.redisqueue
import laravel.queue.sqsqueue
import laravel.redis
import sync
import time

// app_queue builds the application's queue: the connections config.queue
// names, then packages' and the application's own, the jobs they list, and
// where failed jobs are kept. It returns the problems it finds, for
// startup.
fn app_queue(cfg &config.Config, settings db.Settings, redis_connections &redis.Connections, logger &log.Logger, caches &cache.Caches, jobs []queue.Definition, packages map[string]queue.Connection, own map[string]queue.Connection) (queue.Queue, []string) {
	mut problems := []string{}
	has_db := settings.connections.len > 0
	for d in jobs {
		problems << d.check_models(settings.connections.keys(), has_db)
	}
	c := caches.default_cache
	sqs_options := fn [caches, c, logger] (name string, conn config.QueueConnection, mut problems []string) sqsqueue.Options {
		if conn.sqs.overflow_store == '' {
			return sqsqueue.Options{
				cache:  c
				logger: logger.in_package('laravel/queue/sqsqueue')
			}
		}
		store := caches.named(conn.sqs.overflow_store) or {
			problems << "laravel: the ${name} queue connection's overflow_store can't be used: ${err.msg()}"
			c
		}
		return sqsqueue.Options{
			cache:  store
			logger: logger.in_package('laravel/queue/sqsqueue')
		}
	}
	mut connections := map[string]queue.Connection{}
	mut names := cfg.queue.connections.keys()
	names.sort()
	for name in names {
		conn := cfg.queue.connections[name] or { continue }
		match conn.driver {
			'database' {
				if conn.connection != '' && conn.connection !in settings.connections {
					problems << 'laravel: the ${name} queue connection\'s connection is "${conn.connection}", which isn\'t a connection in config.database.connections'
				}
				connections[name] = queue.Connection{
					driver: queue.new_database_driver(conn.connection, conn.table)
					queue:  conn.queue
				}
			}
			'redis' {
				// Every application has a redis connection, so its client is
				// made on first use, and an application without Redis makes
				// none. One whose Redis connection isn't configured fails
				// when it's used.
				if conn.connection !in cfg.redis.connections {
					connections[name] = queue.Connection{
						driver: queue.unavailable(error('laravel: the queue connection ${name} uses the Redis connection "${conn.connection}", which isn\'t in config.redis.connections'))
						queue:  conn.queue
					}
					continue
				}
				connections[name] = queue.Connection{
					driver: queue.Driver(&RedisQueue{
						connections: redis_connections
						connection:  conn.connection
						block_for:   conn.block_for
					})
					queue:  conn.queue
				}
			}
			'sqs' {
				connections[name] = queue.Connection{
					driver: queue.Driver(sqsqueue.new(conn.sqs, sqs_options(name, conn, mut
						problems)))
					queue:  conn.queue
				}
			}
			'cloud' {
				connections[name] = queue.Connection{
					driver: queue.Driver(sqsqueue.new_cloud(conn.sqs, conn.cloud, sqs_options(name,
						conn, mut problems)))
					queue:  conn.queue
				}
			}
			'sync' {
				connections[name] = queue.Connection{
					driver: queue.SyncDriver{}
					queue:  conn.queue
				}
			}
			'discard' {
				connections[name] = queue.Connection{
					driver: queue.DiscardDriver{}
					queue:  conn.queue
				}
			}
			else {
				if name in own || name in packages {
					continue
				}
				problems << 'laravel: the queue connection ${name} has the driver "${conn.driver}", which isn\'t a queue driver: use database, redis, sqs, sync, or discard, or set Options.queue_connections["${name}"] to a driver of your own'
			}
		}
	}
	for name, conn in packages {
		connections[name] = conn
	}
	for name, conn in own {
		connections[name] = conn
	}
	if conn := cfg.queue.connections[cfg.queue.default] {
		if conn.driver == 'database' && !has_db && cfg.queue.default !in own && cfg.queue.default !in packages {
			problems << 'laravel: QUEUE_CONNECTION is set to database, but the application has no database: set DATABASE_URL, or use QUEUE_CONNECTION=sync'
		}
	}
	if cfg.queue.failed.connection != '' && cfg.queue.failed.connection !in settings.connections {
		problems << 'laravel: DB_QUEUE_FAILED_CONNECTION is set to "${cfg.queue.failed.connection}", which isn\'t a connection in config.database.connections'
	}
	if cfg.queue.batches.connection != '' && cfg.queue.batches.connection !in settings.connections {
		problems << 'laravel: config.queue.batches.connection is "${cfg.queue.batches.connection}", which isn\'t a connection in config.database.connections'
	}
	batches := if has_db {
		?&queue.BatchStore(queue.new_batch_store(cfg.queue.batches.connection, cfg.queue.batches.table,
			cfg.queue.batches.jobs_table))
	} else {
		none
	}
	failed := if has_db && !cfg.queue.failed.discard {
		?&queue.FailedJobs(queue.new_failed_jobs(cfg.queue.failed.connection, cfg.queue.failed.table))
	} else {
		none
	}
	q, queue_problems := queue.new(
		default:     cfg.queue.default
		connections: connections
		testing:     cfg.app.env == config.testing
		jobs:        jobs
		cache:       c
		failed:      failed
		batches:     batches
		logger:      logger.in_package('laravel/queue')
		processed:   fn [logger] (ctx context.Context, e queue.JobProcessed) {
			event.dispatch(ctx, e) or {
				logger.error(log.with_logged_error(ctx, err), err.msg(), log.attr('event', 'queue.JobProcessed'))
			}
		}
		failed_job:  fn [logger] (ctx context.Context, e queue.JobFailed) {
			event.dispatch(ctx, e) or {
				logger.error(log.with_logged_error(ctx, err), err.msg(), log.attr('event', 'queue.JobFailed'))
			}
		}
		skipped:     fn [logger] (ctx context.Context, e queue.UniqueJobSkipped) {
			event.dispatch(ctx, e) or {
				logger.error(log.with_logged_error(ctx, err), err.msg(), log.attr('event', 'queue.UniqueJobSkipped'))
			}
		}
		cache_store: fn [caches] (name string) !&cache.Cache {
			return caches.named(name)
		}
		unit:        fn (ctx context.Context) context.Context {
			return foundation.with_unit(feature.fresh(cache.with_memos(ctx)))
		}
	)
	problems << queue_problems
	if cfg.queue.default in connections {
		q.check_connection(cfg.queue.default) or { problems << err.msg() }
	}
	if cfg.mail.queue_connection != '' {
		q.check_connection(cfg.mail.queue_connection) or {
			problems << 'laravel: MAIL_QUEUE_CONNECTION is set to "${cfg.mail.queue_connection}", so email can\'t be queued: ${err.msg()}'
		}
	}
	if cfg.sms.queue_connection != '' {
		q.check_connection(cfg.sms.queue_connection) or {
			problems << 'laravel: SMS_QUEUE_CONNECTION is set to "${cfg.sms.queue_connection}", so text messages can\'t be queued: ${err.msg()}'
		}
	}
	if cfg.broadcasting.queue_connection != '' {
		q.check_connection(cfg.broadcasting.queue_connection) or {
			problems << 'laravel: BROADCAST_QUEUE_CONNECTION is set to "${cfg.broadcasting.queue_connection}", so broadcasts can\'t be queued: ${err.msg()}'
		}
	}
	return q, problems
}

// RedisQueue is a redis queue driver that makes its Redis client the first
// time it's used.
@[heap]
struct RedisQueue {
	connection string
	block_for  time.Duration
mut:
	connections &redis.Connections = unsafe { nil }
	mu          &sync.Mutex        = sync.new_mutex()
	driver      ?&redisqueue.Driver
}

fn (mut q RedisQueue) open() !&redisqueue.Driver {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	if d := q.driver {
		return d
	}
	client := q.connections.client(q.connection)!
	d := redisqueue.new(client, q.block_for)
	q.driver = d
	return d
}

fn (mut q RedisQueue) push(ctx context.Context, name string, payload string, after time.Duration) ! {
	mut d := q.open()!
	d.push(ctx, name, payload, after)!
}

fn (mut q RedisQueue) push_bulk(ctx context.Context, name string, payloads []string) ! {
	mut d := q.open()!
	d.push_bulk(ctx, name, payloads)!
}

fn (mut q RedisQueue) reserve(ctx context.Context, queues []string) !(queue.Reserved, bool) {
	mut d := q.open()!
	return d.reserve(ctx, queues)
}

fn (mut q RedisQueue) clear(ctx context.Context, name string) !i64 {
	mut d := q.open()!
	return d.clear(ctx, name)
}

fn (mut q RedisQueue) sizes(ctx context.Context, name string) !queue.Sizes {
	mut d := q.open()!
	return d.sizes(ctx, name)
}
