module queue

import time

// Recorder takes the jobs an application dispatches in place of its
// connections, as queuetest's fake does.
pub interface Recorder {
	// records reports whether the recorder takes jobs of the type named.
	records(name string) bool
mut:
	record(job Pushed)
}

// Pushed is a job a Recorder took: its ID, its type's name, its fields as
// JSON, and where and when it would have gone.
pub struct Pushed {
pub:
	id         string
	job        string
	data       string
	connection string
	queue      string
	delay      time.Duration
	// value is the job as it was dispatched, with its models read back
	// without their relationships, when it has model fields, whose keys
	// are all its data holds; nil for a job without them.
	value voidptr
}

// fake makes r take every job the application dispatches. It returns
// false, and changes nothing, when a fake is there already.
pub fn (q Queue) fake(r Recorder) bool {
	mut s := q.shared
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if _ := s.fake {
		return false
	}
	s.fake = r
	return true
}

fn (q Queue) recorded(out Routed, wait time.Duration) bool {
	mut s := q.shared
	s.mu.lock()
	mut fake := s.fake or {
		s.mu.unlock()
		return false
	}
	s.mu.unlock()
	if !fake.records(out.p.job) {
		return false
	}
	fake.record(Pushed{
		id:         out.p.id
		job:        out.p.job
		data:       out.p.data
		connection: out.connection
		queue:      out.queue
		delay:      wait
		value:      out.p.value
	})
	return true
}
