module db

import context
import net.urllib
import os
import rand

// SchemaDump is a database's schema, followed by the rows of its
// migrations table, that dump_schema writes and a Migrator loads.
pub struct SchemaDump {
pub:
	// path is the dump's file, for messages. A .dump file is a PostgreSQL
	// archive, which pg_restore loads.
	path     string
	contents string
}

// dump_schema writes the schema of the context's database to a file,
// followed by the rows of its migrations table unless you leave them out,
// so migrate can load the file into a new database in place of running
// the migrations it squashes. It runs the database's own command-line
// client: pg_dump, mysqldump or sqlite3.
pub fn dump_schema(given context.Context, path string, without_migration_data bool) ! {
	ctx := writer(given)
	if in_transaction(ctx) {
		return error('db: dumping a schema needs a connection of its own, but this context is in a transaction')
	}
	mut pool := pool_of(ctx)!
	migration_data := !without_migration_data && has_table(ctx, migrations_table)!
	saved := match pool.dialect {
		.postgres { dump_postgres(ctx, pool, migration_data)! }
		.mysql, .mariadb { dump_mysql(pool, migration_data)! }
		.sqlite { dump_sqlite(ctx, pool, migration_data)! }
	}
	os.write_file(path, saved)!
}

fn pool_of(ctx context.Context) !&Pool {
	d := from(ctx)!
	return d.pool(connection_name(ctx, d))
}

// load_schema loads a dump into the context's database.
fn load_schema(ctx context.Context, squash SchemaDump) ! {
	mut pool := pool_of(ctx)!
	match pool.dialect {
		.postgres {
			args, env := postgres_arguments(pool.options.url)!
			file := temp_file('laravel-schema-', squash.contents)!
			defer {
				os.rm(file) or {}
			}
			if squash.path.ends_with('.dump') {
				mut all := ['--no-owner', '--no-acl', '--clean', '--if-exists']
				all << args
				all << file
				run_client('pg_restore', all, env)!
			} else {
				mut all := ['-v', 'ON_ERROR_STOP=1', '--file=' + file]
				all << args
				run_client('psql', all, env)!
			}
			// The dump's session changed settings that a pooled connection
			// may have read, such as the search path of its functions.
			pool.close_idle()
		}
		.mysql, .mariadb {
			options, database := mysql_options(pool.options.url)!
			file := temp_file('laravel-schema-', squash.contents)!
			defer {
				os.rm(options) or {}
				os.rm(file) or {}
			}
			run_client('mysql', ['--defaults-extra-file=' + options, '--database=' + database,
				'--execute=source ${file}'], map[string]string{})!
		}
		.sqlite {
			path, memory := sqlite_path(pool.options)
			if memory {
				unprepared(ctx, squash.contents) or {
					return error('db: load the schema dump: ${err.msg()}')
				}
				return
			}
			file := temp_file('laravel-schema-', squash.contents)!
			defer {
				os.rm(file) or {}
			}
			run_client('sqlite3', [path, '.read ${sqlite_argument(file)}'], map[string]string{})!
		}
	}
}

fn temp_file(prefix string, contents string) !string {
	path := os.join_path(os.temp_dir(), '${prefix}${os.getpid()}-${rand_suffix()}')
	os.write_file(path, contents)!
	os.chmod(path, 0o600) or {}
	return path
}

fn rand_suffix() string {
	return rand.hex(16)
}

fn dump_postgres(ctx context.Context, pool &Pool, migration_data bool) !string {
	args, env := postgres_arguments(pool.options.url)!
	out := os.join_path(os.temp_dir(), 'laravel-dump-${os.getpid()}-${rand_suffix()}')
	defer {
		os.rm(out) or {}
	}
	mut schema_args := ['--no-owner', '--no-acl']
	schema_args << args
	schema_args << ['--schema-only', '--file=' + out]
	run_client('pg_dump', schema_args, env)!
	mut saved := os.read_file(out)!
	if !migration_data {
		return saved
	}
	schema := select_one[string](ctx, 'select current_schema()')!
	mut data_args := ['--no-owner', '--no-acl']
	data_args << args
	data_args << ['-t', '${schema}.${migrations_table}', '--data-only', '--file=' + out]
	run_client('pg_dump', data_args, env)!
	saved += os.read_file(out)!
	return saved
}

// postgres_arguments turns a URL into the flags and the environment of
// PostgreSQL's clients, so the password is never on a command line.
fn postgres_arguments(url string) !([]string, map[string]string) {
	u := urllib.parse(url) or { return error("db: the database URL isn't valid") }
	query := u.query()
	mut user := query.get('user') or { '' }
	mut password := query.get('password') or { '' }
	if info := u.user {
		user = info.username
		if info.password_set {
			password = info.password
		}
	}
	host := if u.hostname() != '' { u.hostname() } else { query.get('host') or { '' } }
	port := if u.port() != '' { u.port() } else { query.get('port') or { '' } }
	name := if u.path.trim_left('/') != '' {
		u.path.trim_string_left('/')
	} else {
		query.get('dbname') or { '' }
	}
	mut args := []string{}
	if name != '' {
		args << '--dbname=' + name
	}
	if host != '' {
		args << '--host=' + host
	}
	if port != '' {
		args << '--port=' + port
	}
	if user != '' {
		args << '--username=' + user
	}
	mut env := map[string]string{}
	if password != '' {
		env['PGPASSWORD'] = password
	}
	if mode := query.get('sslmode') {
		if mode != '' {
			env['PGSSLMODE'] = mode
		}
	}
	return args, env
}

const mysql_column_statistics = '--column-statistics=0'
const mysql_gtids = '--set-gtid-purged=OFF'

fn dump_mysql(pool &Pool, migration_data bool) !string {
	options, database := mysql_options(pool.options.url)!
	out := os.join_path(os.temp_dir(), 'laravel-dump-${os.getpid()}-${rand_suffix()}')
	defer {
		os.rm(options) or {}
		os.rm(out) or {}
	}
	mut base := ['--defaults-extra-file=' + options, '--no-tablespaces', '--skip-add-locks',
		'--skip-comments', '--skip-set-charset', '--tz-utc', mysql_column_statistics]
	if pool.dialect != .mariadb {
		base << mysql_gtids
	}
	mut saved := mysqldump(mut base, database, ['--routines', '--no-data'], out)!
	saved = without_auto_increment(saved)
	if !migration_data {
		return saved
	}
	saved += mysqldump(mut base, database, [migrations_table, '--no-create-info', '--skip-extended-insert',
		'--skip-routines', '--compact', '--complete-insert'], out)!
	return saved
}

// mysqldump runs the client, without the flags that this client doesn't
// know: MariaDB's has no column statistics and no GTID flag.
fn mysqldump(mut base []string, database string, args []string, out string) !string {
	for {
		mut all := base.clone()
		all << '--result-file=' + out
		all << database
		all << args
		run_client('mysqldump', all, map[string]string{}) or {
			message := err.msg()
			if mysql_column_statistics in base
				&& (message.contains('column-statistics') || message.contains('column_statistics')) {
				base = base.filter(it != mysql_column_statistics)
				continue
			}
			if mysql_gtids in base && message.contains('set-gtid-purged') {
				base = base.filter(it != mysql_gtids)
				continue
			}
			return err
		}
		return os.read_file(out)
	}
	return ''
}

// without_auto_increment removes each table's next id, which would make
// two dumps of one schema differ.
fn without_auto_increment(saved string) string {
	marker := 'auto_increment='
	lower := saved.to_lower()
	mut out := []u8{cap: saved.len}
	mut i := 0
	for i < saved.len {
		if saved[i].is_space() {
			mut j := i
			for j < saved.len && saved[j].is_space() {
				j++
			}
			if lower[j..].starts_with(marker) {
				mut k := j + marker.len
				digits := k
				for k < saved.len && saved[k].is_digit() {
					k++
				}
				if k > digits {
					i = k
					continue
				}
			}
		}
		out << saved[i]
		i++
	}
	return out.bytestr()
}

// mysql_options writes the connection's settings to a file that only
// MySQL's clients read, so the password is never on a command line, and
// returns the file's path and the database's name.
fn mysql_options(url string) !(string, string) {
	u := urllib.parse(url) or { return error("db: the database URL isn't valid") }
	host := if u.hostname() != '' { u.hostname() } else { '127.0.0.1' }
	port := if u.port() != '' { u.port() } else { '3306' }
	mut user := ''
	mut password := ''
	if info := u.user {
		user = info.username
		password = info.password
	}
	options := '[client]\nprotocol=tcp\nhost=${option_value(host)}\nport=${option_value(port)}\nuser=${option_value(user)}\npassword=${option_value(password)}\n'
	path := temp_file('laravel-mysql-', options)!
	return path, u.path.trim_string_left('/')
}

fn option_value(value string) string {
	return '"' + value.replace('\\', '\\\\').replace('"', '\\"') + '"'
}

fn dump_sqlite(ctx context.Context, pool &Pool, migration_data bool) !string {
	path, memory := sqlite_path(pool.options)
	if memory {
		return error("db: sqlite3 can't open an in-memory database, so it can't dump one")
	}
	mut schema := run_client('sqlite3', [path, '.schema --indent'], map[string]string{})!
	schema = without_sqlite_tables(schema)
	shadows := select[string](ctx, "select name from pragma_table_list where schema = 'main' and type = 'shadow'")!
	for name in shadows {
		schema = without_shadow_table(schema, name)
	}
	mut saved := schema + '\n'
	if !migration_data {
		return saved
	}
	data := run_client('sqlite3', [path, ".dump '${migrations_table}'"], map[string]string{})!
	for line in data.split_into_lines() {
		start := line.trim_left(' \t').to_lower()
		if start.starts_with('--') || (start.starts_with('insert') && start.len > 6
			&& start[6].is_space()) {
			saved += line + '\n'
		}
	}
	return saved
}

// without_sqlite_tables removes SQLite's own tables, such as
// sqlite_sequence, which it makes itself.
fn without_sqlite_tables(schema string) string {
	marker := 'create table sqlite_'
	mut out := schema
	for {
		start := out.to_lower().index(marker) or { break }
		end := out.index_after(');', start) or { break }
		mut after := end + 2
		if after >= out.len || out[after] !in [`\r`, `\n`] {
			break
		}
		for after < out.len && out[after] in [`\r`, `\n`] {
			after++
		}
		out = out[..start] + out[after..]
	}
	return out
}

// without_shadow_table removes a table that a virtual table keeps for
// itself, which the virtual table's own statement makes.
fn without_shadow_table(schema string, name string) string {
	mut kept := []string{}
	lines := schema.split('\n')
	mut i := 0
	for i < lines.len {
		line := lines[i]
		if line.starts_with("CREATE TABLE IF NOT EXISTS '${name}'")
			|| line.starts_with('CREATE TABLE IF NOT EXISTS "${name}"') {
			// The statement runs to the line that ends it.
			for i < lines.len && !lines[i].trim_right('\r').ends_with(';') {
				i++
			}
			i++
			continue
		}
		kept << line
		i++
	}
	return kept.join('\n')
}

fn sqlite_argument(path string) string {
	return "'" + path.replace("'", "''") + "'"
}

// sqlite_path returns the file of a SQLite URL, and whether the database
// is in memory.
fn sqlite_path(options Options) (string, bool) {
	rest := options.url.trim_string_left('sqlite:').trim_string_left('//')
	path := rest.all_before('?')
	if path == ':memory:' {
		return '', true
	}
	if !os.is_abs_path(path) && options.base_path != '' {
		return os.join_path(options.base_path, path), false
	}
	return path, false
}

const client_packages = {
	'pg_dump':    "PostgreSQL's client, such as the `postgresql-client` package"
	'pg_restore': "PostgreSQL's client, such as the `postgresql-client` package"
	'psql':       "PostgreSQL's client, such as the `postgresql-client` package"
	'mysqldump':  'the MySQL or MariaDB client, such as the `mysql-client` package'
	'mysql':      'the MySQL or MariaDB client, such as the `mysql-client` package'
	'sqlite3':    'the `sqlite3` package'
}

// run_client runs a database's command-line client and returns what it
// printed.
fn run_client(client string, args []string, env map[string]string) !string {
	path := os.find_abs_path_of_executable(client) or {
		return error("db: schema dumps need `${client}`, which isn't installed; install ${client_packages[client]}")
	}
	mut process := os.new_process(path)
	process.set_args(args)
	mut environment := os.environ()
	for name, value in env {
		environment[name] = value
	}
	process.set_environment(environment)
	process.set_redirect_stdio()
	process.run()
	out := process.stdout_slurp()
	problem := process.stderr_slurp()
	process.wait()
	code := process.code
	process.close()
	if code != 0 {
		message := if problem.trim_space() != '' { problem.trim_space() } else { 'exit status ${code}' }
		return error('db: `${client}` failed: ${message}')
	}
	return out
}
