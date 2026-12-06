module config

// Workflow says where durable workflows keep their runs.
pub struct Workflow {
pub mut:
	// store names where Laravel keeps workflow runs, from WORKFLOW_STORE:
	// database or memory, or a package's. Empty, it's memory in tests and
	// database otherwise.
	store string
	// connection names the database store's connection in
	// config.database.connections, from DB_WORKFLOW_CONNECTION; the default
	// one when it's empty.
	connection string
}

fn workflow_from_env(mut env Env) Workflow {
	return Workflow{
		store:      env.string('WORKFLOW_STORE', '').to_lower()
		connection: env.string('DB_WORKFLOW_CONNECTION', '')
	}
}
