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
	file     map[string]string // what the .env file set, before the process environment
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
		env.file = vars.clone()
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

// dotenv returns the variables the .env file set, so the application can
// copy them into the process environment for libraries that read it.
pub fn (e &Env) dotenv() map[string]string {
	return e.file.clone()
}

// parse_dotenv reads a .env file: KEY=VALUE lines, comments, an optional
// `export`, and quoted values. Double-quoted values understand \n, \r, \"
// and \\, and may span lines. Unquoted and double-quoted values expand
// ${NAME} and $NAME from earlier lines or the process environment; write
// \$ for a dollar sign. Single-quoted values are taken as they are.
pub fn parse_dotenv(content string) !map[string]string {
	mut out := map[string]string{}
	src := content.replace('\r\n', '\n')
	mut i := 0
	mut line := 1
	for i < src.len {
		ch := src[i]
		if ch == `\n` {
			line++
			i++
			continue
		}
		if ch == ` ` || ch == `\t` {
			i++
			continue
		}
		if ch == `#` {
			for i < src.len && src[i] != `\n` {
				i++
			}
			continue
		}
		mut j := i
		for j < src.len && src[j] != `=` && src[j] != `\n` {
			j++
		}
		if j >= src.len || src[j] == `\n` {
			return error('line ${line}: expected KEY=VALUE')
		}
		mut key := src[i..j].trim_space()
		if key.starts_with('export ') {
			key = key[7..].trim_space()
		}
		if key == '' || !key.bytes().all(it.is_letter() || it.is_digit() || it == `_` || it == `.`) {
			return error('line ${line}: invalid variable name "${key}"')
		}
		i = j + 1
		for i < src.len && (src[i] == ` ` || src[i] == `\t`) {
			i++
		}
		mut value := ''
		if i < src.len && (src[i] == `"` || src[i] == `\'`) {
			quote := src[i]
			started := line
			mut buf := []u8{}
			mut k := i + 1
			mut closed := false
			for k < src.len {
				c := src[k]
				if quote == `"` && c == `\\` && k + 1 < src.len {
					next := src[k + 1]
					match next {
						`n` {
							buf << `\n`
						}
						`r` {
							buf << `\r`
						}
						`$` {
							// stays escaped until variables are expanded
							buf << `\\`
							buf << `$`
						}
						else {
							buf << next
						}
					}
					k += 2
					continue
				}
				if c == quote {
					closed = true
					break
				}
				if c == `\n` {
					line++
				}
				buf << c
				k++
			}
			if !closed {
				kind := if quote == `"` { 'double' } else { 'single' }
				return error('line ${started}: unterminated ${kind} quote')
			}
			value = if quote == `"` { expand_vars(buf.bytestr(), out) } else { buf.bytestr() }
			i = k + 1
			for i < src.len && src[i] != `\n` {
				i++
			}
		} else {
			mut k := i
			for k < src.len && src[k] != `\n` {
				k++
			}
			mut raw := src[i..k]
			if idx := raw.index(' #') {
				raw = raw[..idx]
			}
			value = expand_vars(raw.trim_space(), out)
			i = k
		}
		out[key] = value
	}
	return out
}

fn is_var_name(s string) bool {
	return s != '' && !s[0].is_digit() && s.bytes().all(it.is_letter() || it.is_digit() || it == `_`)
}

// expand_vars replaces ${NAME} and $NAME with the variable's value from
// vars, or else from the process environment.
fn expand_vars(value string, vars map[string]string) string {
	if !value.contains('$') {
		return value
	}
	mut out := []u8{cap: value.len}
	mut i := 0
	for i < value.len {
		c := value[i]
		if c == `\\` && i + 1 < value.len && value[i + 1] == `$` {
			out << `$`
			i += 2
			continue
		}
		if c == `$` && i + 1 < value.len {
			mut name := ''
			mut next := i
			if value[i + 1] == `{` {
				close := value.index_after_('}', i + 2)
				if close > 0 {
					name = value[i + 2..close]
					next = close + 1
				}
			} else {
				mut k := i + 1
				for k < value.len && (value[k].is_letter() || value[k].is_digit() || value[k] == `_`) {
					k++
				}
				name = value[i + 1..k]
				next = k
			}
			if is_var_name(name) {
				out << (vars[name] or { os.getenv(name) }).bytes()
				i = next
				continue
			}
		}
		out << c
		i++
	}
	return out.bytestr()
}
