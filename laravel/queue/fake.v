module queue

import time

// Recorder takes the jobs an application dispatches in place of its
// connections, as queuetest's fake does.
pub interface Recorder {
	// records reports whether the recorder takes jobs of the type named.
	records(name string) bool
mut:
	record(job Pushed)
	record_batch(batch Batched)
}

// Queued is a job, or a callback, of a recorded chain or batch: its type's
// name and its fields as JSON, or a batch inside a chain.
pub struct Queued {
pub:
	job   string
	data  string
	value voidptr
	batch ?&Batched
}

// Batched is a batch a Recorder took: its jobs (each member a list, of one
// job or a chain's), its callbacks and where it would have gone.
pub struct Batched {
pub:
	id             string
	name           string
	jobs           [][]Queued
	then           []Queued
	catch          []Queued
	finally        []Queued
	allow_failures bool
	connection     string
	queue          string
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
	// chain is the rest of the job's chain, and batch its batch's ID.
	chain []Queued
	batch string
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
		chain:      read_back_chain(out.p.chain.jobs)
		batch:      out.p.batch
	})
	return true
}

fn read_back_chain(links []Link) []Queued {
	mut out := []Queued{}
	for l in links {
		if b := l.batch {
			out << Queued{
				batch: &Batched{
					...batched(b)
				}
			}
		} else if j := l.job {
			out << Queued{
				job:   j.job
				data:  j.data
				value: j.value
			}
		}
	}
	return out
}

fn batched(spec &BatchSpec) Batched {
	callbacks := fn (list []Encoded) []Queued {
		return list.map(Queued{
			job:  it.job
			data: it.data
		})
	}
	return Batched{
		id:             spec.id
		name:           spec.name
		jobs:           spec.jobs.map(read_back_chain(it.jobs))
		then:           callbacks(spec.options.then)
		catch:          callbacks(spec.options.catch)
		finally:        callbacks(spec.options.finally)
		allow_failures: spec.options.allow_failures
		connection:     spec.connection
		queue:          spec.queue
	}
}

// recorded_batch hands a batch to the fake, and reports whether there is
// one.
fn (q Queue) recorded_batch(spec &BatchSpec) bool {
	mut s := q.shared
	s.mu.lock()
	mut fake := s.fake or {
		s.mu.unlock()
		return false
	}
	s.mu.unlock()
	fake.record_batch(batched(spec))
	return true
}
