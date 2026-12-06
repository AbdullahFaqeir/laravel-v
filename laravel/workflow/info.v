module workflow

import time
import laravel.jinja
import laravel.log

// RunInfo holds a run and its journal for display, as find returns it.
// It encodes to JSON for progress endpoints with json.
pub struct RunInfo {
pub:
	// id is the run's ID.
	id RunID
	// workflow is the workflow's registered name.
	workflow string
	// status is the run's current Status.
	status Status
	// output holds the JSON-encoded return value of a completed run, or ''.
	output string
	// error holds the failure message or the cancellation reason, or ''.
	error string
	// wake_at is when an unfinished run next wakes, or the zero time.
	wake_at time.Time
	// created_at is when the run started.
	created_at time.Time
	// finished_at is when the run ended, or the zero time.
	finished_at time.Time
	// attributes holds the run's labels.
	attributes map[string]string
	// purged reports whether the run's data was deleted when it finished.
	purged bool
	// steps lists the run's journal entries, in the order it reached them.
	steps []StepInfo
}

// StepInfo is one journal entry of a run, as RunInfo shows it.
pub struct StepInfo {
pub:
	// kind is the entry's Kind.
	kind Kind
	// name is the step or sleep name, the wait token, or the inbox token
	// and read number.
	name string
	// status is pending, completed, or failed.
	status Status
	// tries is how many times a step ran.
	tries int
	// error is the error of a step's last failed try.
	error string
	// wake_at is when the sleep ends, the wait times out, or the next try
	// runs, or the zero time.
	wake_at time.Time
	// started_at is when the run first reached the entry.
	started_at time.Time
	// finished_at is when the entry completed or failed, or the zero time.
	finished_at time.Time
	// timed_out reports whether a wait or an inbox read gave up without a
	// value.
	timed_out bool
}

// new_run_info returns the RunInfo of run with its entries.
pub fn new_run_info(run RunRecord, entries []Entry) RunInfo {
	return RunInfo{
		id:          run.id
		workflow:    run.workflow
		status:      run.status
		output:      run.output
		error:       run.error
		wake_at:     if run.status.ended() { time.Time{} } else { run.wake_at }
		created_at:  run.created_at
		finished_at: run.finished_at
		attributes:  run.attributes.clone()
		purged:      run.purge && run.status.ended()
		steps:       entries.map(StepInfo{
			kind:        it.kind
			name:        it.name
			status:      it.status
			tries:       it.tries
			error:       it.error
			wake_at:     it.wake_at
			started_at:  it.started_at
			finished_at: it.finished_at
			timed_out:   (it.kind == .wait || it.kind == .inbox) && it.status == .completed
				&& it.output == ''
		})
	}
}

// waiting_for returns the tokens an unfinished run waits for now.
pub fn (r RunInfo) waiting_for() []string {
	if r.status.ended() {
		return []
	}
	mut tokens := []string{}
	for step in r.steps {
		if step.status != .pending {
			continue
		}
		if step.kind == .wait {
			tokens << step.name
		} else if step.kind == .inbox {
			i := step.name.last_index(' #') or { continue }
			tokens << step.name[..i]
		}
	}
	return tokens
}

// step returns the entry of kind called name, or none.
pub fn (r RunInfo) step(kind Kind, name string) ?StepInfo {
	for s in r.steps {
		if s.kind == kind && s.name == name {
			return s
		}
	}
	return none
}

// json returns the run as the Go port's RunInfo encodes to JSON: its
// output as the JSON it holds, or null, and the zero times left out.
pub fn (r RunInfo) json() jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('id'), jinja.from_str(r.id))
	m.insert(jinja.from_str('workflow'), jinja.from_str(r.workflow))
	m.insert(jinja.from_str('status'), jinja.from_str(r.status.str()))
	m.insert(jinja.from_str('output'), if r.output == '' {
		jinja.none_value
	} else {
		jinja.from_json(r.output) or { jinja.none_value }
	})
	if r.error != '' {
		m.insert(jinja.from_str('error'), jinja.from_str(r.error))
	}
	if !is_zero(r.wake_at) {
		m.insert(jinja.from_str('wake_at'), jinja.from_str(rfc3339(r.wake_at)))
	}
	m.insert(jinja.from_str('created_at'), jinja.from_str(rfc3339(r.created_at)))
	if !is_zero(r.finished_at) {
		m.insert(jinja.from_str('finished_at'), jinja.from_str(rfc3339(r.finished_at)))
	}
	mut attributes := jinja.new_value_map()
	mut names := r.attributes.keys()
	names.sort()
	for name in names {
		attributes.insert(jinja.from_str(name), jinja.from_str(r.attributes[name]))
	}
	m.insert(jinja.from_str('attributes'), jinja.from_map(attributes))
	m.insert(jinja.from_str('purged'), jinja.from_bool(r.purged))
	m.insert(jinja.from_str('steps'), jinja.from_seq(r.steps.map(it.json())))
	return jinja.from_map(m)
}

fn (s StepInfo) json() jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('kind'), jinja.from_str(s.kind.str()))
	m.insert(jinja.from_str('name'), jinja.from_str(s.name))
	m.insert(jinja.from_str('status'), jinja.from_str(s.status.str()))
	m.insert(jinja.from_str('tries'), jinja.from_int(s.tries))
	if s.error != '' {
		m.insert(jinja.from_str('error'), jinja.from_str(s.error))
	}
	if !is_zero(s.wake_at) {
		m.insert(jinja.from_str('wake_at'), jinja.from_str(rfc3339(s.wake_at)))
	}
	m.insert(jinja.from_str('started_at'), jinja.from_str(rfc3339(s.started_at)))
	if !is_zero(s.finished_at) {
		m.insert(jinja.from_str('finished_at'), jinja.from_str(rfc3339(s.finished_at)))
	}
	m.insert(jinja.from_str('timed_out'), jinja.from_bool(s.timed_out))
	return jinja.from_map(m)
}

// rfc3339 writes t as Go's time.Time writes itself in JSON: RFC 3339,
// with the fraction of a second, without its trailing zeros.
pub fn rfc3339(t time.Time) string {
	return log.rfc3339_nano(t)
}
