module laravel

import context
import os
import time
import laravel.fasthttp
import net
import sync.stdatomic
import net.http
import laravel.cache
import laravel.feature
import laravel.foundation
import laravel.console
import laravel.crypt
import laravel.db
import laravel.log
import laravel.view
import laravel.terminal
import laravel.web

// call runs a command line, such as ['migrate', '--force'], or serve when
// it names no command, and returns the process's exit status. It prints
// the failure, as the Go port's Run does: an exit's error when it has one,
// and nothing for an exit without one. SIGINT and SIGTERM end the
// command's context, unless it traps them.
pub fn (mut a Application) call(words []string) int {
	mut c := console.standard()
	a.call_line(program_name(), words, mut c, true, map[string]string{}) or {
		if printed := printed_error(err) {
			c.error(printed.msg())
		}
		return exit_code(err)
	}
	return 0
}

// call_with runs a command line with c for its input and output, and
// returns how it failed, as the Go port's App.Call does. It doesn't trap
// signals, so the command stops only when it ends.
pub fn (mut a Application) call_with(mut c console.Console, words []string) ! {
	a.call_line(program_name(), words, mut c, false, map[string]string{})!
}

// run_command runs a command line given as its name and the console it
// parsed, and returns its exit status, printing its failure.
pub fn (mut a Application) run_command(name string, mut c console.Console) int {
	mut words := [name]
	words << c.args
	for option, values in c.repeated {
		for value in values {
			words << '--${option}=${value}'
		}
	}
	a.call_line(program_name(), words, mut c, false, map[string]string{}) or {
		if printed := printed_error(err) {
			c.error(printed.msg())
		}
		return exit_code(err)
	}
	return 0
}

// all_commands returns Laravel's commands and the application's own.
fn (a &Application) all_commands() []console.Command {
	mut all := builtin_commands()
	all << a.commands
	return all
}

// call_line runs a command line: it finds the command, reads its options
// and arguments, and runs it inside the trace that parent's traceparent
// names, as a scheduled task runs its command, or the one TRACEPARENT
// names. With listen, SIGINT and SIGTERM end the command's context,
// unless it traps them, and the signals it traps reach its console.
fn (mut a Application) call_line(program string, words []string, mut c console.Console, listen bool, parent map[string]string) ! {
	name, args := command_name(words)
	commands := a.all_commands()
	cmd := find_command(commands, name) or { return unknown_command(program, name) }
	flags := declare(cmd)
	parsed := parse(program, cmd, flags, args)!
	if parsed.quiet && parsed.verbose > 0 {
		return reject_arguments(program, cmd, "argument `--quiet` can't be used with `--verbose`")
	}
	if parsed.quiet {
		c.verbosity = .quiet
	} else if parsed.verbose > 0 {
		c.verbosity = unsafe { console.Verbosity(if parsed.verbose > 3 { 3 } else { parsed.verbose }) }
	}
	if parsed.help {
		if cmd.name() == 'help' {
			// help -h lists the commands, as help with no command does.
		}
		write_help(mut c, command_help(program, cmd, flags, c.stdout_colors()))
		return
	}
	if parsed.no_interaction {
		c.input = none
	}
	c.args = parsed.args
	c.options = parsed.options.clone()
	c.repeated = parsed.repeated.clone()
	c.flags = flags
	a.run_found(program, cmd, mut c, listen, parent)!
}

fn write_help(mut c console.Console, text string) {
	mut out := c.stdout_writer()
	out.write((text + '\n').bytes()) or {}
}

// run_found runs a command whose line was read.
fn (mut a Application) run_found(program string, cmd console.Command, mut c console.Console, listen bool, parent map[string]string) ! {
	name := cmd.name()
	mut base := foundation.with_unit(feature.fresh(cache.with_memos(db.track_writes(a.context()))))
	mut parent_ctx := base
	mut ctx := base
	mut listening := Listening{}
	if listen {
		ctx, listening = listen_for_signals(ctx, cmd, mut c)
	}
	defer {
		listening.stop()
	}
	// Every line a command logs records its name, but for a long-running
	// one, such as serve or queue:work, whose requests and jobs tag their
	// own lines.
	if !a.long_running(name) {
		ctx = log.with_entry(ctx, log.attr('command', name))
	}
	// A long-running command of the application's that asks for them runs
	// the ticks while it runs.
	host := Host{
		kind:    .command
		command: name
	}
	mut ticking := &Ticking(unsafe { nil })
	if a.long_running(name) && a.with_ticks(name) {
		ctx = with_host(ctx, host)
		ticking = a.start_ticks(host)
	}
	started := time.now()
	traced, mut span := a.start_command_span(ctx, name, parent)
	ctx = traced
	mut failure := a.run_one(program, cmd, ctx, mut c)
	if err := failure {
		if err is console.UsageError {
			failure = reject_arguments(program, cmd, err.msg())
		} else if listen && listening.signalled() && context_ended(ctx) && !context_ended(parent_ctx)
			&& is_canceled(err) {
			failure = interrupted_exit()
		}
	}
	warn := fn [mut c] (msg string) {
		c.warn(msg)
	}
	if ticking != unsafe { nil } {
		a.finish_ticks(mut ticking, host, warn)
	} else {
		a.wait_for_background(warn)
	}
	code := if err := failure { exit_code(err) } else { 0 }
	a.finish_command(ctx, cmd, failure, code, started)
	if mut s := span {
		end_command_span(mut s, code, failure)
	}
	if err := failure {
		return err
	}
}

// interrupted_exit is a command that stopped because the process was told
// to stop: it exits with status 130 and prints nothing more.
fn interrupted_exit() IError {
	return console.ExitError{
		code: 130
	}
}

fn is_canceled(err IError) bool {
	return err.msg() in ['context canceled', 'context deadline exceeded']
}

// run_one runs a command, and returns its failure. A built-in command
// prints its own failure and returns its status.
fn (mut a Application) run_one(program string, cmd console.Command, ctx context.Context, mut c console.Console) ?IError {
	if cmd is Builtin {
		if cmd.name == 'make:migration' && c.flag_string('create') != '' && c.flag_string('table') != '' {
			return console.usage("argument `--create` can't be used with `--table`")
		}
		code := a.run_builtin(program, cmd.name, ctx, mut c)
		if code != 0 {
			return console.ExitError{
				code: code
			}
		}
		return none
	}
	mut out := CommandOutcome{}
	run_command_recovered(cmd, ctx, mut c, mut out)
	return out.err
}

struct CommandOutcome {
mut:
	err ?IError
}

// run_recovered runs a command, and makes its panic a web.PanicError, so
// it's reported and exits with status 1, as a returned error does.
// recover() only works directly in a defer block.
fn run_command_recovered(cmd console.Command, ctx context.Context, mut c console.Console, mut out CommandOutcome) {
	defer {
		if msg := recover() {
			out.err = web.PanicError{
				message: '${msg}'
			}
		}
	}
	mut command := cmd
	command.run(ctx, mut c) or { out.err = err }
}
// long_running_builtins are the built-in commands that run until they're
// stopped, as the Go port's commands with LongRunning.
const long_running_builtins = ['serve', 'queue:work', 'schedule:work', 'reverb:start']

fn (a &Application) long_running(name string) bool {
	if name in long_running_builtins {
		return true
	}
	for cmd in a.commands {
		if cmd.name() == name && cmd is console.LongRunning {
			return cmd.long_running()
		}
	}
	return false
}

// with_ticks reports whether a command of the application's runs the
// ticks.
fn (a &Application) with_ticks(name string) bool {
	for cmd in a.commands {
		if cmd.name() == name && cmd is console.WithTicks {
			return cmd.with_ticks()
		}
	}
	return false
}

// finish_command reports the command's failure and logs that it
// finished, with its exit code and duration, at the debug level. A command
// that chose its status with a console.ExitError, or that stopped because
// its context ended, didn't fail, so it isn't reported.
fn (a &Application) finish_command(ctx context.Context, cmd console.Command, failure ?IError, code int, started time.Time) {
	if err := failure {
		chose := err is console.ExitError
		stopped := context_ended(ctx) && is_canceled(err)
		if !chose && !stopped {
			// The console prints the error, so the report leaves the
			// terminal's channels out and reaches the others.
			web.report(context.with_value(ctx, printed_key, context.Any(true)), err)
		}
	}
	cache.wait(ctx)
	a.logger.in_package('laravel').debug(ctx, 'command finished', log.attr('exit_code', code), log.attr('duration_ms',
		f64(time.since(started).microseconds()) / 1000))
}

struct Builtin {
	name        string
	description string
}

fn (b Builtin) name() string {
	return b.name
}

fn (b Builtin) description() string {
	return b.description
}

fn (b Builtin) run(_ context.Context, mut _ console.Console) ! {}

fn builtin_commands() []console.Command {
	mut all := [
		console.Command(Builtin{'help', 'Display help for a command'}),
		Builtin{'list', 'List the available commands'},
		Builtin{'serve', 'Serve the application'},
		Builtin{'reverb:start', 'Start the Reverb server'},
		Builtin{'route:list', 'List registered routes'},
		Builtin{'about', 'Display basic information about the application'},
		Builtin{'key:generate', 'Generate an application key'},
		Builtin{'cache:clear', 'Clear the application cache'},
		Builtin{'cache:prune', 'Prune expired cache entries'},
		Builtin{'migrate', 'Run the pending migrations'},
		Builtin{'migrate:fresh', 'Drop all tables and run every migration'},
		Builtin{'migrate:status', 'List migrations and their status'},
		Builtin{'schema:dump', 'Dump the database schema to a file'},
		Builtin{'db:seed', 'Seed the database'},
		Builtin{'db:wipe', 'Drop all tables'},
		Builtin{'make:migration', 'Create a migration'},
		Builtin{'feature:purge', 'Delete stored feature values'},
		Builtin{'search:import', "Import a searchable model's rows into its index"},
		Builtin{'search:flush', "Remove all documents from a model's search index"},
		Builtin{'search:index', "Create each searchable model's index and update its settings"},
		Builtin{'search:delete-index', 'Delete a search index'},
	]
	for b in queue_builtins() {
		all << console.Command(b)
	}
	for b in schedule_builtins() {
		all << console.Command(b)
	}
	for b in workflow_builtins() {
		all << console.Command(b)
	}
	for b in maintenance_builtins() {
		all << console.Command(b)
	}
	all << console.Command(Builtin{'make:command', 'Create a command'})
	all << console.Command(Builtin{'make:job', 'Create a queued job'})
	all << console.Command(Builtin{'vendor:publish', 'Publish Laravel or package views'})
	return all
}

fn (mut a Application) run_builtin(program string, name string, ctx context.Context, mut c console.Console) int {
	if name.starts_with('migrate') || name.starts_with('db:') || name in ['make:migration', 'schema:dump'] {
		return a.database_command(name, ctx, mut c)
	}
	if name.starts_with('queue:') {
		return a.queue_command(name, ctx, mut c)
	}
	if name.starts_with('schedule:') {
		return a.schedule_command(name, ctx, mut c)
	}
	if name in ['make:command', 'make:job', 'vendor:publish'] {
		if name == 'make:command' {
			a.make_command(mut c) or { return fail_command(mut c, err) }
		} else if name == 'make:job' {
			a.make_job(mut c) or { return fail_command(mut c, err) }
		} else {
			a.publish_views(mut c) or { return fail_command(mut c, err) }
		}
		return 0
	}
	if name in ['down', 'up'] {
		return a.maintenance_command(name, ctx, mut c)
	}
	if name.starts_with('workflow:') {
		return a.workflow_command(name, ctx, mut c)
	}
	match name {
		'help' {
			commands := a.all_commands()
			if c.args.len == 0 {
				c.line(listing(program, commands, c.stdout_colors()))
				return 0
			}
			cmd := find_command(commands, c.args[0]) or {
				err := unknown_command(program, c.args[0])
				if printed := printed_error(err) {
					c.error(printed.msg())
				}
				return exit_code(err)
			}
			c.line(command_help(program, cmd, declare(cmd), c.stdout_colors()))
		}
		'list' {
			c.line(listing(program, a.all_commands(), c.stdout_colors()))
		}
		'route:list' {
			filter := RouteFilter{
				path:    c.flag_string('path')
				method:  c.flag_string('method')
				name:    c.flag_string('name')
				handler: c.flag_string('handler')
			}
			a.list_routes(mut c, filter, c.flag_bool('json'), c.flag_bool('middleware')
				|| int(c.verbosity) >= int(console.Verbosity.verbose)) or {
				c.error(err.msg())
				return 1
			}
		}
		'about' {
			cfg := a.app.config
			builtin_table(mut c, ['Environment', ''], [
				['Application Name', cfg.app.name],
				['Laravel Version', version],
				['V Version', 'V ${@VCURRENTHASH}'],
				['Environment', cfg.app.env],
				['Debug Mode', if cfg.app.debug { 'ENABLED' } else { 'OFF' }],
				['URL', cfg.app.url],
			])
		}
		'cache:clear' {
			a.clear_cache(ctx, mut c) or {
				c.error(err.msg())
				return 1
			}
		}
		'cache:prune' {
			a.prune_cache(ctx, mut c) or {
				c.error(err.msg())
				return 1
			}
		}
		'feature:purge' {
			a.purge_features(ctx, mut c) or {
				c.error(err.msg())
				return 1
			}
		}
		'search:import', 'search:flush', 'search:index', 'search:delete-index' {
			a.search_command(name, ctx, mut c) or {
				c.error(err.msg())
				return 1
			}
		}
		'reverb:start' {
			a.reverb_start(ctx, mut c) or {
				c.error(err.msg())
				return 1
			}
		}
		'key:generate' {
			a.generate_key(mut c) or {
				c.error(err.msg())
				return 1
			}
		}
		'serve' {
			server := a.app.config.server
			host := if c.flag_string('host') != '' { c.flag_string('host') } else { server.host }
			port := if c.has_option('port') { c.option('port', '').int() } else { server.port }
			a.serve(host, port) or {
				c.error(err.msg())
				return 1
			}
		}
		else {}
	}
	return 0
}

// builtin_table writes a built-in command's listing to standard output:
// columns without a border under muted headers, all but the first
// wrapping to the terminal's width, as the Go port's built-in commands
// write theirs. An application's own tables, from the console's table,
// have a border.
fn builtin_table(mut c console.Console, headers []string, rows [][]string) {
	out := c.stdout_writer()
	c.line(terminal.table(headers, rows, c.stdout_colors(), terminal.columns(out)).trim_string_right('\n'))
}

// generate_key sets APP_KEY in .env to a new random key for APP_CIPHER,
// starting from .env.example when there is no .env. With --show it only
// prints the key; an existing key stays unless --force replaces it.
fn (a &Application) generate_key(mut c console.Console) ! {
	app := a.app.config.app
	key := crypt.generate_key(app.cipher)
	if c.flag_bool('show') {
		c.line(key)
		return
	}
	if app.key != '' && !c.flag_bool('force') {
		return error('an application key is already set; pass `--force` to replace it, which signs out every visitor and makes existing encrypted data unreadable unless the old key is in `APP_PREVIOUS_KEYS`')
	}
	path := os.join_path(a.app.root, '.env')
	mut contents := ''
	if os.exists(path) {
		contents = os.read_file(path)!
	} else if os.exists(os.join_path(a.app.root, '.env.example')) {
		contents = os.read_file(os.join_path(a.app.root, '.env.example'))!
	}
	line := 'APP_KEY=' + key
	mut lines := contents.split('\n')
	mut replaced := false
	for i, text in lines {
		if is_key_line(text) {
			lines[i] = line
			replaced = true
		}
	}
	mut updated := lines.join('\n')
	if !replaced {
		if updated != '' && !updated.ends_with('\n') {
			updated += '\n'
		}
		updated += line + '\n'
	}
	os.write_file(path, updated)!
	os.chmod(path, 0o600) or {}
	c.success('Application key set.')
}

// is_key_line reports whether a line of .env sets APP_KEY, as the Go
// port's `^[ \t]*(?:export[ \t]+)?APP_KEY[ \t]*=` matches it.
fn is_key_line(text string) bool {
	mut rest := text.trim_left(' \t')
	if rest.starts_with('export') && rest.len > 6 && rest[6] in [` `, `\t`] {
		rest = rest[6..].trim_left(' \t')
	}
	if !rest.starts_with('APP_KEY') {
		return false
	}
	return rest[7..].trim_left(' \t').starts_with('=')
}

// serve runs the HTTP server until SIGINT or SIGTERM, then drains in-flight
// requests for up to SERVER_SHUTDOWN_TIMEOUT seconds. It uses fasthttp's
// event loop: net.http keeps a thread per open connection, so a few idle
// connections could stall it.
pub fn (mut a Application) serve(host string, port int) ! {
	ensure_free(host, port)!
	mut s := a.server(host, port)!
	// Connections the handlers take over count until they close.
	a.reload_streams.server = s
	h := s.handle()
	timeout := a.app.config.server.shutdown_timeout
	// The signal handler only raises a flag: it runs on the event loop's
	// thread, and shutdown() waits for that loop, so calling it there would
	// deadlock. A watcher thread performs the shutdown instead.
	mut stop := stdatomic.new_atomic(false)
	stopper := fn [mut stop] (_ os.Signal) {
		stop.store(true)
	}
	os.signal_opt(.int, stopper) or {}
	os.signal_opt(.term, stopper) or {}
	mut streams := a.reload_streams
	spawn fn [h, timeout, mut stop, mut streams] () {
		for !stop.load() {
			time.sleep(50 * time.millisecond)
		}
		streams.stop()
		eprintln('\nShutting down...')
		h.shutdown(timeout: timeout * time.second) or { eprintln(err) }
	}()
	served := Host{
		kind: .server
	}
	a.serving = served
	mut ticking := a.start_ticks(served)
	println('\n  INFO  Server running on [http://${host}:${port}].\n\n  Press Ctrl+C to stop the server\n')
	s.run()!
	// Streamed responses are sent from their own threads: they finish, or
	// event streams see the server stop, within the shutdown timeout.
	a.wait_for_streams(timeout * time.second)
	// The requests have ended: the background work they started, and the
	// ticks, finish before the process does.
	a.finish_ticks(mut ticking, served, fn (msg string) {
		eprintln('  WARN  ${msg}')
	})
}

// ensure_free fails when another process already listens on the address.
// fasthttp binds with SO_REUSEPORT, so without this check a second server
// on the same port would start and quietly take a share of the first one's
// requests. A plain listener can't share a port, so it finds out.
fn ensure_free(host string, port int) ! {
	v6 := host.contains(':')
	addr := if v6 { '[${host}]:${port}' } else { '${host}:${port}' }
	mut probe := net.listen_tcp(if v6 { net.AddrFamily.ip6 } else { net.AddrFamily.ip },
		addr) or { return error('Failed to listen on ${addr}: the address is already in use or unavailable.') }
	probe.close() or {}
}

// server builds the HTTP server without starting it.
pub fn (a &Application) server(host string, port int) !&fasthttp.Server {
	return fasthttp.new_server(fasthttp.ServerConfig{
		family:                if host.contains(':') { .ip6 } else { .ip }
		host:                  host
		port:                  port
		handler:               handle_fasthttp
		user_data:             voidptr(a)
		// Bodies are read into memory before routing, so the server caps
		// them at the largest limit any route allows.
		max_request_body_size: a.table.largest_body()
		max_connections:       a.app.config.server.max_connections
	})
}

fn slice_text(buf []u8, s fasthttp.Slice) string {
	return buf[s.start..s.start + s.len].bytestr()
}

fn handle_fasthttp(req fasthttp.HttpRequest) !fasthttp.HttpResponse {
	a := unsafe { &Application(req.user_data) }
	// The reload stream stays open until the server stops, so it takes the
	// connection over from the event loop.
	if a.app.config.app.debug && a.health != view.reload_path
		&& slice_text(req.buffer, req.method) == 'GET'
		&& slice_text(req.buffer, req.path).all_before('?') == view.reload_path {
		a.open_reload_stream(req.client_conn_fd)
		return fasthttp.HttpResponse{
			takeover_mode: .manual
		}
	}
	// The request lives on the heap: a streamed body is sent from another
	// thread after this function returns.
	mut r := &web.Request{
		...web.new_request(slice_text(req.buffer, req.method), slice_text(req.buffer, req.path))
	}
	r.body = slice_text(req.buffer, req.body)
	if peer := net.peer_addr_from_socket_handle(req.client_conn_fd) {
		r.ip = peer.str().all_before_last(':').trim('[]')
	}
	for line in slice_text(req.buffer, req.header_fields).split('\r\n') {
		if i := line.index(':') {
			name := line[..i].trim_space()
			if name != '' {
				r.header.add_custom(name, line[i + 1..].trim_space()) or {}
			}
		}
	}
	res := a.handle_safely(mut r)
	is_head := r.method == 'HEAD'
	mut head := 'HTTP/1.1 ${res.status} ${http.status_from_int(res.status).str()}\r\n'
	for key in res.header.keys() {
		lower := key.to_lower()
		if lower == 'content-length' || (res.is_stream() && lower in ['transfer-encoding', 'connection']) {
			continue
		}
		for v in res.header.custom_values(key) {
			head += '${key}: ${v.replace_each(['\r', '', '\n', ''])}\r\n'
		}
	}
	if res.is_stream() {
		a.send_streamed(req.client_conn_fd, head, res, mut r)
		return fasthttp.HttpResponse{
			takeover_mode: .manual
		}
	}
	r.finish()
	if res.status >= 200 && res.status != 204 && res.status != 304 {
		head += 'Content-Length: ${res.body.len}\r\n'
	}
	head += '\r\n'
	return fasthttp.HttpResponse{
		content: if is_head { head.bytes() } else { (head + res.body).bytes() }
	}
}

// handle_safely is handle behind one last recover, so that a panic in the
// kernel itself answers with a bare 500 and the worker thread lives on.
fn (a &Application) handle_safely(mut r web.Request) web.Response {
	mut res := web.Response{
		status: 500
		body:   'Server Error'
	}
	a.handle_into(mut r, mut res)
	return res
}

fn (a &Application) handle_into(mut r web.Request, mut res web.Response) {
	defer {
		if msg := recover() {
			eprintln('kernel panic: ${msg}')
		}
	}
	res = a.handle(mut r)
}

fn (a &Application) clear_cache(ctx context.Context, mut c console.Console) ! {
	store, name := a.command_cache(ctx, c.args)!
	store.flush(ctx)!
	if store.store().type_name().ends_with('MemoryStore') {
		c.warn('Cache store `${name}` only reaches this process, so other processes keep their entries.')
	}
	c.success('Cache store `${name}` cleared.')
}

fn (a &Application) prune_cache(ctx context.Context, mut c console.Console) ! {
	store, name := a.command_cache(ctx, c.args)!
	if !store.prune(ctx)! {
		c.info("Cache store `${name}` expires its entries itself, so there's nothing to prune.")
		return
	}
	c.success('Expired entries pruned from cache store `${name}`.')
}

// command_cache returns the cache store a cache command's arguments name,
// or the application's cache without one, and the store's name.
fn (a &Application) command_cache(ctx context.Context, args []string) !(&cache.Cache, string) {
	if args.len == 0 {
		return cache.from(ctx), a.app.config.cache.store
	}
	return cache.named_store(ctx, args[0])!, args[0]
}
