module db

import context
import sync
import time

// Watched is a statement that runs now, with the context that may cancel
// it.
struct Watched {
	ctx context.Context
mut:
	conn  Conn
	fired bool
}

// Watcher interrupts the statements whose context is canceled while they
// run, as database/sql stops a query when its context ends. One thread
// looks at the running statements every few milliseconds, so a statement
// costs a map entry, not a thread of its own.
@[heap]
struct Watcher {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	items   map[u64]Watched
	next    u64
	started bool
}

const watcher = &Watcher{}

const watch_every = 5 * time.millisecond

// watch notes a statement that runs on conn with ctx, and returns its
// number for unwatch.
fn watch(ctx context.Context, conn Conn) u64 {
	mut w := unsafe { watcher }
	w.mu.lock()
	w.next++
	id := w.next
	w.items[id] = Watched{
		ctx:  ctx
		conn: conn
	}
	if !w.started {
		w.started = true
		spawn w.run()
	}
	w.mu.unlock()
	return id
}

// unwatch forgets a statement that ended, and reports whether its
// context canceled it.
fn unwatch(id u64) bool {
	mut w := unsafe { watcher }
	w.mu.lock()
	mut fired := false
	if item := w.items[id] {
		fired = item.fired
	}
	w.items.delete(id)
	w.mu.unlock()
	return fired
}

fn (mut w Watcher) run() {
	for {
		time.sleep(watch_every)
		w.mu.lock()
		for id, item in w.items {
			if item.fired {
				continue
			}
			if _ := canceled(item.ctx) {
				mut conn := item.conn
				conn.interrupt()
				w.items[id] = Watched{
					ctx:   item.ctx
					conn:  item.conn
					fired: true
				}
			}
		}
		w.mu.unlock()
	}
}
