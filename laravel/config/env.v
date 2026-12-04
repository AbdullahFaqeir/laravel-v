// Module config reads the application's settings from the environment and
// the .env file. Invalid values never stop the read: each getter returns its
// fallback and records the problem, and the application lists every problem
// at startup before serving anything.
module config

import os
import strconv

// Env holds environment variables: the .env file, overridden by the
// process environment, overridden by explicit values (in tests).
@[heap]
pub struct Env {
mut:
	vars     map[string]string
	problems []string
	reported map[string]bool
}

// new_env returns an Env populated only from vars, for tests.
pub fn new_env(vars map[string]string) &Env {
	return &Env{
		vars: vars.clone()
	}
}

// read_env loads `.env` from dir (a missing file is fine), then lets the
// process environment override it.
pub fn read_env(dir string) &Env {
	return read_env_files(dir, ['.env'])
}

// read_testing_env prefers `.env.testing` and falls back to `.env`.
pub fn read_testing_env(dir string) &Env {
	return read_env_files(dir, ['.env.testing', '.env'])
}

fn read_env_files(dir string, files []string) &Env {
	mut env := &Env{}
	for name in files {
		path := os.join_path(dir, name)
		if !os.exists(path) {
			continue
		}
		content := os.read_file(path) or {
			env.record(name, 'config: ${path}: ${err}')
			break
		}
		vars := parse_dotenv(content) or {
			env.record(name, 'config: ${path}: ${err}')
			break
		}
		for k, v in vars {
			env.vars[k] = v
		}
		break
	}
	for k, v in os.environ() {
		env.vars[k] = v
	}
	return env
}

// with overrides variables, as tests do with `APP_ENV=testing`.
pub fn (mut e Env) with(vars map[string]string) {
	for k, v in vars {
		e.vars[k] = v
	}
}

fn (mut e Env) record(name string, problem string) {
	if name in e.reported {
		return
	}
	e.reported[name] = true
	e.problems << problem
}

fn is_blank(value string) bool {
	return value.to_lower() in ['', 'null', '(null)', 'empty', '(empty)']
}

fn unquote(value string) string {
	if value.len >= 2 && ((value[0] == `"` && value[value.len - 1] == `"`)
		|| (value[0] == `'` && value[value.len - 1] == `'`)) {
		return value[1..value.len - 1]
	}
	return value
}

// lookup returns the variable's value, treating blank-like values as unset.
pub fn (e &Env) lookup(name string) ?string {
	value := unquote((e.vars[name] or { '' }).trim_space())
	if is_blank(value) {
		return none
	}
	return value
}

pub fn (e &Env) string(name string, fallback string) string {
	return e.lookup(name) or { fallback }
}

// require returns the value, recording a problem when it is unset.
pub fn (mut e Env) require(name string) string {
	return e.lookup(name) or {
		e.record(name, 'config: ${name} is required')
		''
	}
}

pub fn (mut e Env) int(name string, fallback int) int {
	raw := e.lookup(name) or { return fallback }
	return strconv.atoi(raw) or {
		e.record(name, 'config: ${name} is set to "${raw}", which isn\'t a whole number')
		fallback
	}
}

pub fn (mut e Env) bool(name string, fallback bool) bool {
	raw := e.lookup(name) or { return fallback }
	return match raw.to_lower() {
		'true', '1', 'on', 'yes', '(true)' {
			true
		}
		'false', '0', 'off', 'no', '(false)' {
			false
		}
		else {
			e.record(name, 'config: ${name} is set to "${raw}", which isn\'t true or false')
			fallback
		}
	}
}

// list splits on commas, trimming items and dropping empty ones.
pub fn (e &Env) list(name string) []string {
	raw := e.lookup(name) or { return [] }
	return raw.split(',').map(it.trim_space()).filter(it != '')
}

// value parses with a custom function, recording `which <error>` on failure.
pub fn (mut e Env) value[T](name string, fallback T, parse fn (string) !T) T {
	raw := e.lookup(name) or { return fallback }
	return parse(raw) or {
		e.record(name, 'config: ${name} is set to "${raw}", which ${err.msg()}')
		fallback
	}
}

// problems lists every invalid or missing variable found so far.
pub fn (e &Env) problems() []string {
	return e.problems.clone()
}

// vars returns a copy of all variables, for exporting to the process.
pub fn (e &Env) vars() map[string]string {
	return e.vars.clone()
}

// parse_dotenv reads KEY=VALUE lines with comments, `export`, quotes and
// escapes in double quotes, like the .env files Laravel applications use.
pub fn parse_dotenv(content string) !map[string]string {
	mut out := map[string]string{}
	for i, raw_line in content.split_into_lines() {
		mut line := raw_line.trim_space()
		if line == '' || line.starts_with('#') {
			continue
		}
		if line.starts_with('export ') {
			line = line[7..].trim_space()
		}
		eq := line.index('=') or { return error('line ${i + 1}: expected KEY=VALUE') }
		key := line[..eq].trim_space()
		if key == '' || !key.bytes().all(it.is_letter() || it.is_digit() || it == `_` || it == `.`) {
			return error('line ${i + 1}: invalid variable name "${key}"')
		}
		mut value := line[eq + 1..].trim_space()
		if value.starts_with('"') {
			end := closing_quote(value, `"`) or {
				return error('line ${i + 1}: unterminated double quote')
			}
			value = value[1..end].replace('\\n', '\n').replace('\\"', '"').replace('\\\\', '\\')
		} else if value.starts_with("'") {
			end := closing_quote(value, `'`) or {
				return error('line ${i + 1}: unterminated single quote')
			}
			value = value[1..end]
		} else if idx := value.index(' #') {
			value = value[..idx].trim_space()
		}
		out[key] = value
	}
	return out
}

fn closing_quote(value string, q u8) ?int {
	mut i := 1
	for i < value.len {
		if value[i] == `\\` && q == `"` {
			i += 2
			continue
		}
		if value[i] == q {
			return i
		}
		i++
	}
	return none
}
