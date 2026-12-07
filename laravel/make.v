module laravel

import os
import laravel.console
import laravel.regexp
import laravel.str

// commands_dir is where make:command writes commands, in the application's
// directory.
const commands_dir = 'commands'

// jobs_dir is where make:job writes jobs, in the application's directory.
const jobs_dir = 'jobs'

// v_keywords are the words V keeps for itself, which can't name a type.
const v_keywords = ['as', 'asm', 'assert', 'atomic', 'break', 'const', 'continue', 'defer', 'else',
	'enum', 'false', 'fn', 'for', 'go', 'goto', 'if', 'import', 'in', 'interface', 'is', 'isreftype',
	'lock', 'match', 'module', 'mut', 'none', 'or', 'pub', 'return', 'rlock', 'select', 'shared',
	'sizeof', 'spawn', 'static', 'struct', 'true', 'type', 'typeof', 'union', 'unsafe', 'volatile',
	'__global', '__offsetof']

// make_command writes a command into the commands directory, and adds it
// to the list that all() returns in its commands.v, as the Go port's
// make:command does with its All list.
fn (a &Application) make_command(mut c console.Console) ! {
	if c.args.len == 0 {
		return error('missing required argument `NAME`: the command\'s type, such as PrunePosts, or its name, such as posts:prune')
	}
	name := c.args[0]
	type_name, command_name := command_names(name) or {
		return error('command name `${name}` needs to start with a letter and have only letters, digits, colons, dashes, and underscores')
	}
	if !regexp.must_compile(r'^[A-Z][A-Za-z0-9]*$').match_string(type_name)
		|| type_name in v_keywords {
		return error('command name `${name}` needs to start with a letter and have only letters, digits, colons, dashes, and underscores')
	}
	file := str.snake(type_name)
	if file.ends_with('_test') {
		return error("command name `${name}` can't end in `test`, since V builds a file whose name ends in `_test.v` only for tests")
	}
	dir := os.join_path(a.app.config.app.base_path, commands_dir)
	display := '${commands_dir}/${file}.v'
	target := os.join_path(dir, file + '.v')
	if os.exists(target) {
		return error('a command already exists in `${display}`')
	}
	list_path := os.join_path(dir, 'commands.v')
	list, created := add_to_all(list_path, '${commands_dir}/commands.v', 'console.Command(${type_name}{})',
		commands_file)!
	os.mkdir_all(dir)!
	os.write_file(target, command_stub(module_name(dir, 'commands'), type_name, command_name))!
	os.write_file(list_path, list)!
	c.success('Command created at `${display}`.')
	if created {
		c.info('Register your commands with `commands: commands.all()` in `bootstrap/app.v`.')
	}
}

// command_names returns a command's type name and its name on the command
// line: PrunePosts and posts:prune are PrunePosts and prune-posts or
// posts:prune.
fn command_names(name_in string) ?(string, string) {
	name := name_in.trim_space()
	if !regexp.must_compile(r'^[A-Za-z][A-Za-z0-9]*(?:[:_-][A-Za-z0-9]+)*$').match_string(name) {
		return none
	}
	if name.contains_any(':-_') {
		// posts:prune is the PrunePosts command, as Laravel names its own,
		// such as cache:clear for clearing the cache.
		mut words := []string{}
		if name.contains(':') {
			words << separated(name.all_after(':'))
			words << separated(name.all_before(':'))
		} else {
			words << separated(name)
		}
		mut type_name := ''
		for word in words {
			type_name += word[..1].to_upper() + word[1..]
		}
		return type_name, name.to_lower()
	}
	type_name := name[..1].to_upper() + name[1..]
	return type_name, str.kebab(type_name)
}

// separated splits s at colons, dashes and underscores.
fn separated(s string) []string {
	return s.split_any(':-_').filter(it != '')
}

// commands_file is a new commands.v, with %s for its first entry.
const commands_file = 'module commands

import laravel.console

// all are the application\'s commands.
pub fn all() []console.Command {
	return [
		%s,
	]
}
'

fn command_stub(mod string, type_name string, command_name string) string {
	return 'module ${mod}

import context
import laravel.console

// ${type_name} is the ${command_name} command.
pub struct ${type_name} {}

pub fn (_ ${type_name}) name() string {
	return \'${command_name}\'
}

pub fn (_ ${type_name}) description() string {
	return \'Describe the command\'
}

// run does the command\'s work. Read its options with c.option, such as
// c.has_option(\'force\') for --force.
pub fn (_ ${type_name}) run(_ context.Context, mut c console.Console) ! {
	c.success(\'Done.\')
}
'
}

// make_job writes a job into the jobs directory, or into the module that
// name starts with, as in orders.Fulfill, and adds it to the list that
// all() returns in jobs/jobs.v.
fn (a &Application) make_job(mut c console.Console) ! {
	if c.args.len == 0 {
		return error('missing required argument `NAME`: the job\'s type, such as ProcessPodcast, or orders.Fulfill for a job in the orders module')
	}
	name := c.args[0]
	pkg_dir, type_name, file := parse_job_name(name)!
	base := a.app.config.app.base_path
	list_dir := os.join_path(base, jobs_dir)
	mut entry := 'queue.job[${type_name}]()'
	mut import_path := ''
	if pkg_dir != jobs_dir {
		mod := module_name(os.join_path(base, pkg_dir), pkg_dir.all_after_last('/'))
		entry = 'queue.job[${mod}.${type_name}]()'
		import_path = pkg_dir.replace('/', '.')
	}
	dir := os.join_path(base, pkg_dir)
	display := '${pkg_dir}/${file}.v'
	target := os.join_path(dir, file + '.v')
	if os.exists(target) {
		return error('a job already exists in `${display}`')
	}
	list_path := os.join_path(list_dir, 'jobs.v')
	mut list, created := add_to_all(list_path, '${jobs_dir}/jobs.v', entry, jobs_file)!
	if import_path != '' {
		list = add_import(list, import_path)
	}
	os.mkdir_all(dir)!
	os.mkdir_all(list_dir)!
	os.write_file(target, job_stub(module_name(dir, pkg_dir.all_after_last('/')), type_name))!
	os.write_file(list_path, list)!
	c.success('Job created at `${display}`.')
	if created {
		c.info('Register your jobs with `jobs: jobs.all()` in `bootstrap/app.v`.')
	}
}

// parse_job_name reads make:job's NAME as the job's module directory, its
// type, and its file's name without .v.
fn parse_job_name(name string) !(string, string, string) {
	mut pkg_dir := jobs_dir
	mut type_name := name.trim_space()
	if type_name.contains('.') {
		before := type_name.all_before('.')
		pkg_dir = before
		type_name = type_name.all_after('.')
		if !regexp.must_compile(r'^[a-z][a-z0-9_]*(/[a-z][a-z0-9_]*)*$').match_string(pkg_dir)
			|| pkg_dir.all_after_last('/') in v_keywords {
			return error('module `${before}` needs a lowercase path, such as `orders`')
		}
	}
	type_name = str.upper_first(type_name)
	if type_name.contains_any('-_ ') {
		type_name = str.studly(type_name)
	}
	if !regexp.must_compile(r'^[A-Z][A-Za-z0-9]*$').match_string(type_name)
		|| type_name in v_keywords {
		return error('job name `${name}` needs to start with a letter and have only letters, digits, dashes, and underscores')
	}
	file := str.snake(type_name)
	if file.ends_with('_test') {
		return error("job name `${name}` can't end in `test`, since V builds a file whose name ends in `_test.v` only for tests")
	}
	return pkg_dir, type_name, file
}

// jobs_file is a new jobs.v, with %s for its first entry.
const jobs_file = '// Module jobs holds the application\'s queued jobs.
module jobs

import laravel.queue

// all are the application\'s job types. The queue runs only the types it
// lists.
pub fn all() []queue.Definition {
	return [
		%s,
	]
}
'

fn job_stub(mod string, type_name string) string {
	return 'module ${mod}

import context

pub struct ${type_name} {
}

pub fn (j ${type_name}) handle(ctx context.Context) ! {
}
'
}

// module_name returns the name that the V files in dir declare for their
// module, or else fallback.
fn module_name(dir string, fallback string) string {
	files := os.ls(dir) or { return fallback }
	mut sorted := files.clone()
	sorted.sort()
	for f in sorted {
		if !f.ends_with('.v') || f.ends_with('_test.v') {
			continue
		}
		source := os.read_file(os.join_path(dir, f)) or { continue }
		for line in source.split_into_lines() {
			trimmed := line.trim_space()
			if trimmed.starts_with('module ') {
				return trimmed.all_after('module ').trim_space()
			}
		}
	}
	return fallback
}

// add_to_all returns the list file at path with entry added to the list
// that all() returns, or a new file made from template when there's none,
// and whether it's new. display names the file in errors.
fn add_to_all(path string, display string, entry string, template string) !(string, bool) {
	if !os.exists(path) {
		return template.replace('%s', entry), true
	}
	source := os.read_file(path)!
	at := source.index('pub fn all()') or {
		return error('`${display}` has no `all()` function whose list to add the new type to')
	}
	open := source.index_after('return [', at) or {
		return error('`${display}` has no `all()` function whose list to add the new type to')
	}
	close := source.index_after('\n\t]', open) or {
		return error("`${display}`'s `all()` list doesn't end with a line of its own")
	}
	if source[open..close].contains(entry) {
		return source, false
	}
	return source[..close] + '\n\t\t' + entry + ',' + source[close..], false
}

// add_import returns source with path imported, unless it imports it
// already.
fn add_import(source string, path string) string {
	lines := source.split('\n')
	mut last := -1
	for i, line in lines {
		if line.trim_space() == 'import ${path}' {
			return source
		}
		if line.starts_with('import ') {
			last = i
		}
	}
	mut out := lines.clone()
	if last < 0 {
		for i, line in lines {
			if line.starts_with('module ') {
				out.insert(i + 1, '')
				out.insert(i + 2, 'import ${path}')
				return out.join('\n')
			}
		}
		return source
	}
	out.insert(last + 1, 'import ${path}')
	return out.join('\n')
}
