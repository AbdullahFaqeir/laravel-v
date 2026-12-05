module session

import context
import os
import sync
import time
import laravel.date

// Store keeps encoded sessions by ID.
pub interface Store {
mut:
	// read returns a session's payload, or '' for one the store doesn't
	// keep or that expired.
	read(ctx context.Context, id string) !string
	// write keeps a session's payload.
	write(ctx context.Context, id string, payload string, w Write) !
	// destroy removes a session.
	destroy(ctx context.Context, id string) !
}

// Write is what a store learns with a write.
pub struct Write {
pub:
	// existing says that the session was read from the store, so a store
	// that lost it since (because another request destroyed it, as logging
	// out does) leaves it lost.
	existing   bool
	ip         string
	user_agent string
	user_id    string
}

// UserSessions is a store that knows whose sessions it keeps.
pub interface UserSessions {
mut:
	destroy_others(ctx context.Context, user_id string, except string) !
}

// GarbageCollector is a store whose expired sessions must be swept.
pub interface GarbageCollector {
mut:
	collect_garbage(ctx context.Context) !
}

struct MemorySession {
	payload string
	written time.Time
}

// MemoryStore keeps sessions in memory, for tests and one process.
@[heap]
pub struct MemoryStore {
	lifetime time.Duration
mut:
	mu       &sync.Mutex = sync.new_mutex()
	sessions map[string]MemorySession
}

// new_memory_store returns a store that keeps sessions in memory for
// lifetime after their last write.
pub fn new_memory_store(lifetime time.Duration) &MemoryStore {
	return &MemoryStore{
		lifetime: lifetime
	}
}

pub fn (mut m MemoryStore) read(ctx context.Context, id string) !string {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	s := m.sessions[id] or { return '' }
	if date.now(ctx) - s.written > m.lifetime {
		return ''
	}
	return s.payload
}

pub fn (mut m MemoryStore) write(ctx context.Context, id string, payload string, w Write) ! {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	if w.existing && id !in m.sessions {
		return
	}
	m.sessions[id] = MemorySession{payload, date.now(ctx)}
}

pub fn (mut m MemoryStore) destroy(_ context.Context, id string) ! {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	m.sessions.delete(id)
}

pub fn (mut m MemoryStore) collect_garbage(ctx context.Context) ! {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	at := date.now(ctx)
	for id in m.sessions.keys() {
		if at - m.sessions[id].written > m.lifetime {
			m.sessions.delete(id)
		}
	}
}

// FileStore keeps each session in a file of its ID in a directory, such
// as storage/framework/sessions.
@[heap]
pub struct FileStore {
	dir      string
	lifetime time.Duration
mut:
	mu &sync.Mutex = sync.new_mutex()
}

// new_file_store returns a store that keeps sessions in files in dir for
// lifetime after their last write.
pub fn new_file_store(dir string, lifetime time.Duration) &FileStore {
	return &FileStore{
		dir:      dir
		lifetime: lifetime
	}
}

fn (f &FileStore) path(id string) ?string {
	if !valid_id(id) {
		return none
	}
	return os.join_path(f.dir, id)
}

pub fn (mut f FileStore) read(ctx context.Context, id string) !string {
	path := f.path(id) or { return '' }
	if !os.exists(path) {
		return ''
	}
	modified := time.unix(os.file_last_mod_unix(path))
	if date.now(ctx) - modified > f.lifetime {
		return ''
	}
	// Another request may destroy the session meanwhile, as signing in
	// does: then it is gone, not an error.
	return os.read_file(path) or {
		if !os.exists(path) {
			return ''
		}
		return err
	}
}

pub fn (mut f FileStore) write(ctx context.Context, id string, payload string, w Write) ! {
	path := f.path(id) or { return error('session: invalid session ID') }
	os.mkdir_all(f.dir, mode: 0o700)!
	temp := os.join_path(f.dir, '.${id}-${new_id()[..8]}')
	defer {
		os.rm(temp) or {}
	}
	os.write_file(temp, payload)!
	stamp := date.now(ctx).unix()
	os.utime(temp, stamp, stamp)!
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	if w.existing && !os.exists(path) {
		return
	}
	os.rename(temp, path)!
}

pub fn (mut f FileStore) destroy(_ context.Context, id string) ! {
	path := f.path(id) or { return }
	f.mu.lock()
	defer {
		f.mu.unlock()
	}
	if os.exists(path) {
		os.rm(path)!
	}
}

pub fn (mut f FileStore) collect_garbage(ctx context.Context) ! {
	if !os.is_dir(f.dir) {
		return
	}
	at := date.now(ctx)
	for name in os.ls(f.dir)! {
		path := os.join_path(f.dir, name)
		if !valid_id(name) || at - time.unix(os.file_last_mod_unix(path)) <= f.lifetime {
			continue
		}
		os.rm(path) or {}
	}
}
