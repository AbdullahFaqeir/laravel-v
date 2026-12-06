module workflow

// RunCompleted is dispatched when a workflow's handle returns without an
// error. Event listeners receive the context values captured when the run
// started.
pub struct RunCompleted {
pub:
	// run_id is the ID of the completed run.
	run_id RunID
	// workflow is the workflow's registered name.
	workflow string
}

// RunFailed is dispatched after a run fails permanently and any failed
// method of the workflow has run. Laravel also reports the error in the
// application's log.
pub struct RunFailed {
pub:
	// run_id is the ID of the failed run.
	run_id RunID
	// workflow is the workflow's registered name.
	workflow string
	// error is the message of the error that ended the run.
	error string
}

// RunCancelled is dispatched when cancel or workflow:cancel stops a run.
pub struct RunCancelled {
pub:
	// run_id is the ID of the cancelled run.
	run_id RunID
	// workflow is the workflow's registered name.
	workflow string
	// reason is the optional explanation passed to cancel.
	reason string
}
