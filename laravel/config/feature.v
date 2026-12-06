module config

// Features says where feature flags' values are kept.
pub struct Features {
pub mut:
	// store names the store, from FEATURE_STORE: database or memory, or a
	// package's. Empty, it's database when the application has a database,
	// and memory otherwise.
	store string
	// connection names the database store's connection in
	// config.database.connections, from DB_FEATURE_CONNECTION; the default
	// one when it's empty.
	connection string
	// table names the database store's table, from DB_FEATURE_TABLE.
	table string = 'features'
}

fn features_from_env(mut env Env) Features {
	return Features{
		store:      env.string('FEATURE_STORE', '').to_lower()
		connection: env.string('DB_FEATURE_CONNECTION', '')
		table:      env.string('DB_FEATURE_TABLE', 'features')
	}
}
