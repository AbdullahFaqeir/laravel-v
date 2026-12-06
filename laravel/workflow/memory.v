module workflow

import context
import sync
import time

// MemoryStore is an in-memory Store intended for tests and local
// development. All runs are lost when the process exits, so use
// DatabaseStore in production. Its methods are safe for concurrent use.
@[heap]
pub struct MemoryStore {
mut:
	mu &sync.Mutex = sync.new_mutex()
	// runs are by ID, and order lists them oldest first, since IDs sort by
	// time.
	runs  map[string]&Kept
	order []RunID
	// owners are the run that owns each token, with the number of the
	// value it waits for now, or 0 when it doesn't wait.
	owners map[string]TokenOwner
	// values are the values each run keeps for each of its tokens, in the
	// order they arrived, by run and token.
	values map[string][]string
	// unique are the keys that unfinished runs hold.
	unique map[string]RunID
}

@[heap]
struct Kept {
mut:
	run           RunRecord
	entries       []Entry
	leased_until  time.Time
	lease         Lease
	next_lease    u64
	unique_holder string
}

struct TokenOwner {
	run    RunID
	number int
}

// new_memory_store constructs an empty MemoryStore.
pub fn new_memory_store() &MemoryStore {
	return &MemoryStore{}
}

fn (k &Kept) leased() bool {
	return k.leased_until > time.now()
}

// kept_key is the key of the values run keeps for token.
fn kept_key(run RunID, token string) string {
	return '${run}\x00${token}'
}

fn (s &MemoryStore) holding(id RunID, lease Lease) ?&Kept {
	k := s.runs[id] or { return none }
	if k.run.status == .running && k.lease == lease {
		return k
	}
	return none
}

// other_owner returns the run other than id that owns token.
fn (s &MemoryStore) other_owner(token string, id RunID) ?RunID {
	o := s.owners[token] or { return none }
	if o.run == id {
		return none
	}
	return o.run
}

// release_tokens gives up the run's tokens.
fn (mut s MemoryStore) release_tokens(id RunID) {
	for token, o in s.owners.clone() {
		if o.run == id {
			s.owners.delete(token)
		}
	}
}

// forget_values deletes the values the run keeps.
fn (mut s MemoryStore) forget_values(id RunID) {
	prefix := '${id}\x00'
	for key in s.values.keys() {
		if key.starts_with(prefix) {
			s.values.delete(key)
		}
	}
}

// finish gives up the run's unique key and tokens, and forgets its data
// and values as the way it finished requires.
fn (mut s MemoryStore) finish(id RunID) {
	mut k := s.runs[id] or { return }
	if k.unique_holder != '' {
		s.unique.delete(k.unique_holder)
		k.unique_holder = ''
	}
	if k.run.purge {
		for i in 0 .. k.entries.len {
			k.entries[i].output = ''
			k.entries[i].error = ''
		}
	}
	s.release_tokens(id)
	if k.run.status != .failed || k.run.purge {
		s.forget_values(id)
	}
}

fn clone_record(record RunRecord) RunRecord {
	return RunRecord{
		...record
		attributes: record.attributes.clone()
	}
}

pub fn (mut s MemoryStore) create(_ context.Context, run NewRun) !RunID {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if run.unique != '' {
		if existing := s.unique[run.unique] {
			return existing
		}
	}
	for token in run.tokens {
		if o := s.other_owner(token, run.id) {
			return TokenOwnedError{
				token: token
				owner: o
			}
		}
	}
	if run.unique != '' {
		s.unique[run.unique] = run.id
	}
	for token in run.tokens {
		s.owners[token] = TokenOwner{
			run: run.id
		}
	}
	s.runs[run.id] = &Kept{
		run:           clone_record(new_record(run))
		unique_holder: run.unique
	}
	s.order << run.id
	s.order.sort()
	return RunID('')
}

pub fn (mut s MemoryStore) claim(_ context.Context, id RunID, lease time.Duration) !Claim {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut k := s.runs[id] or { return Claim{
		state: .ended
	} }
	if k.run.status.ended() {
		return Claim{
			state: .ended
		}
	}
	if k.leased() {
		return Claim{
			state: .held
		}
	}
	k.run.status = .running
	k.leased_until = time.now().add(lease)
	k.next_lease++
	k.lease = Lease(k.next_lease.str())
	return Claim{
		state:   .claimed
		run:     clone_record(k.run)
		entries: k.entries.clone()
		lease:   k.lease
	}
}

pub fn (mut s MemoryStore) record(_ context.Context, id RunID, lease Lease, entry Entry) ! {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut k := s.holding(id, lease) or { return lease_lost() }
	for i, e in k.entries {
		if e.kind == entry.kind && e.name == entry.name {
			k.entries[i] = entry
			return
		}
	}
	k.entries << entry
}

pub fn (mut s MemoryStore) wait(_ context.Context, id RunID, lease Lease, token string, number int) !Received {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.holding(id, lease) or { return lease_lost() }
	if o := s.other_owner(token, id) {
		return TokenOwnedError{
			token: token
			owner: o
		}
	}
	values := s.values[kept_key(id, token)] or { []string{} }
	if number >= 1 && number <= values.len {
		s.owners[token] = TokenOwner{
			run: id
		}
		return Received{
			value: values[number - 1]
			ok:    true
		}
	}
	s.owners[token] = TokenOwner{
		run:    id
		number: number
	}
	return Received{}
}

pub fn (mut s MemoryStore) stop_waiting(_ context.Context, id RunID, lease Lease, token string) ! {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.holding(id, lease) or { return lease_lost() }
	if o := s.owners[token] {
		if o.run == id {
			s.owners[token] = TokenOwner{
				run: id
			}
		}
	}
}

pub fn (mut s MemoryStore) resume(_ context.Context, token string, value string) !Resumed {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	o := s.owners[token] or { return Resumed{} }
	key := kept_key(o.run, token)
	mut values := s.values[key] or { []string{} }
	values << value
	s.values[key] = values
	return Resumed{
		owner: o.run
		due:   o.number > 0 && o.number <= values.len
	}
}

pub fn (mut s MemoryStore) waiting(_ context.Context, token string) !Waiter {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if o := s.owners[token] {
		if o.number > 0 {
			return Waiter{
				id:    o.run
				found: true
			}
		}
	}
	return Waiter{}
}

pub fn (mut s MemoryStore) set_attributes(_ context.Context, id RunID, lease Lease, attributes map[string]string) ! {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut k := s.holding(id, lease) or { return lease_lost() }
	k.run.attributes = attributes.clone()
}

pub fn (mut s MemoryStore) renew(_ context.Context, id RunID, lease Lease, duration time.Duration) ! {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut k := s.holding(id, lease) or { return lease_lost() }
	k.leased_until = time.now().add(duration)
}

pub fn (mut s MemoryStore) release(_ context.Context, id RunID, lease Lease, outcome Outcome, now time.Time) ! {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut k := s.holding(id, lease) or { return lease_lost() }
	k.run.end(outcome, now)
	k.leased_until = time.Time{}
	k.lease = ''
	if k.run.status.ended() {
		s.finish(id)
	}
}

pub fn (mut s MemoryStore) find(_ context.Context, id RunID) !Found {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	k := s.runs[id] or { return Found{} }
	return Found{
		run:   clone_record(k.run)
		found: true
	}
}

pub fn (mut s MemoryStore) entries(_ context.Context, id RunID) ![]Entry {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	k := s.runs[id] or { return []Entry{} }
	return k.entries.clone()
}

pub fn (mut s MemoryStore) list(_ context.Context, filter Filter) ![]RunRecord {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut runs := []RunRecord{}
	for i := s.order.len - 1; i >= 0; i-- {
		if filter.limit > 0 && runs.len >= filter.limit {
			break
		}
		k := s.runs[s.order[i]] or { continue }
		if filter.matches(k.run) {
			runs << clone_record(k.run)
		}
	}
	return runs
}

pub fn (mut s MemoryStore) cancel(_ context.Context, id RunID, reason string, now time.Time) !bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut k := s.runs[id] or { return false }
	if k.run.status.ended() {
		return false
	}
	k.run.cancel(reason, now)
	k.leased_until = time.Time{}
	k.lease = ''
	s.finish(id)
	return true
}

pub fn (mut s MemoryStore) retry(_ context.Context, id RunID, now time.Time) !bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut k := s.runs[id] or { return false }
	if k.run.status != .failed || k.run.purge {
		return false
	}
	k.run.status = .pending
	k.run.error = ''
	k.run.wake_at = now
	k.run.finished_at = time.Time{}
	k.entries = k.entries.filter(it.status != .failed)
	return true
}

pub fn (mut s MemoryStore) overdue(_ context.Context, now time.Time) ![]RunRecord {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut resumed := map[string]bool{}
	for token, o in s.owners {
		values := s.values[kept_key(o.run, token)] or { []string{} }
		if o.number > 0 && o.number <= values.len {
			resumed[o.run] = true
		}
	}
	mut out := []RunRecord{}
	for id in s.order {
		k := s.runs[id] or { continue }
		mut due := !is_zero(k.run.wake_at) && k.run.wake_at <= now
		match k.run.status {
			.pending {}
			.waiting { due = due || resumed[id] }
			.running { due = !k.leased() }
			else { due = false }
		}
		if due {
			out << clone_record(k.run)
		}
	}
	return out
}

pub fn (mut s MemoryStore) prune(_ context.Context, before time.Time) !i64 {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	mut deleted := i64(0)
	mut kept := []RunID{}
	for id in s.order {
		k := s.runs[id] or { continue }
		run := k.run
		if !run.status.ended() || is_zero(run.finished_at) || run.finished_at >= before {
			kept << id
			continue
		}
		s.runs.delete(id)
		s.release_tokens(id)
		s.forget_values(id)
		deleted++
	}
	s.order = kept
	return deleted
}

// is_zero reports whether t is the zero time, which stands for no time.
pub fn is_zero(t time.Time) bool {
	return t == time.Time{}
}
