module queue

import context
import time
import laravel.cache
import laravel.log

// A unique job is queued only while no other job of its type with its
// unique ID is queued or running, as Laravel's ShouldBeUnique (neither the
// Go nor the Rust port has them): a dispatch takes a lock in the cache, and
// a dispatch that finds the lock held queues nothing. The lock goes when
// the job ends, but stays while it's released to run again; with
// unique_until_processing it goes as the job starts.
//
//	fn (j UpdateSearchIndex) unique_id() string {
//		return j.product.str()
//	}
//
//	fn (j UpdateSearchIndex) job_options() queue.Options {
//		return queue.Options{unique_for: time.hour}
//	}
//
// The lock is taken as the job is queued: after its transaction commits,
// so a rollback leaves no lock behind. The jobs of a batch aren't unique,
// since a batch waits for each of its jobs.
pub interface Unique {
	unique_id() string
}

// forever is how long a unique job's lock lasts when the job's options
// give no unique_for: until the job ends.
const forever = 365 * 24 * time.hour

// unique_key is the cache key of a unique job's lock.
fn unique_key(job string, id string) string {
	return 'laravel_unique_job:' + job + ':' + id
}

// UniqueJobSkipped is a unique job that wasn't queued, because another of
// its type with its unique ID was queued or running.
pub struct UniqueJobSkipped {
pub:
	// id is the ID the job would have had, and job its name.
	id  string
	job string
	// connection and queue are where it would have gone.
	connection string
	queue      string
}

// unique_cache is the cache that keeps a unique job's lock: the store its
// options name, or the queue's.
fn (q Queue) unique_cache(options Options) !&cache.Cache {
	if options.unique_via == '' {
		return q.shared.cache
	}
	open := q.shared.cfg.cache_store
	if isnil(open) {
		return error('queue: a unique job keeps its lock in the cache store "${options.unique_via}", but the queue has no stores but its own cache')
	}
	return open(options.unique_via)
}

// claim_unique takes a unique job's lock, and reports false when another
// holds it. The payload keeps the lock's owner, so only this job gives the
// lock back.
fn (q Queue) claim_unique(ctx context.Context, mut p Payload, options Options) !bool {
	if p.unique_key == '' {
		return true
	}
	c := q.unique_cache(options)!
	taken := c.lock(p.unique_key, if options.unique_for > 0 { options.unique_for } else { forever })
	if !taken.acquire(ctx)! {
		return false
	}
	p.unique_owner = taken.owner()
	return true
}

// skip_unique tells of a unique job that wasn't queued.
fn (q Queue) skip_unique(ctx context.Context, job Routed) {
	q.shared.logger.debug(ctx, "didn't queue a unique job whose lock another holds", log.attr('job',
		job.p.job), log.attr('key', job.p.unique_key))
	skipped := q.shared.cfg.skipped
	if !isnil(skipped) {
		skipped(ctx, UniqueJobSkipped{
			id:         job.p.id
			job:        job.p.job
			connection: job.connection
			queue:      job.queue
		})
	}
}

// release_unique gives back a unique job's lock, when the job still holds
// it.
fn (q Queue) release_unique(ctx context.Context, p &Payload, options Options) {
	if p.unique_key == '' || p.unique_owner == '' {
		return
	}
	c := q.unique_cache(options) or {
		q.shared.logger.warn(ctx, "a unique job's lock couldn't be released: " + err.msg(),
			log.attr('key', p.unique_key))
		return
	}
	_ := c.restore_lock(p.unique_key, p.unique_owner).release(ctx) or {
		q.shared.logger.warn(ctx, "a unique job's lock couldn't be released: " + err.msg(),
			log.attr('key', p.unique_key))
		false
	}
}
