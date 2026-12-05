// MiniJinja's lexer snapshots (tests/test_lexer.rs).
module jinja

import os
import x.json2

// snapshot_body returns a snapshot's content: what follows its header.
fn snapshot_body(path string) string {
	text := os.read_file(path) or { panic(err) }
	parts := text.split_nth('\n---\n', 2)
	return parts[1].trim_right('\n')
}

struct Settings {
mut:
	keep_trailing_newline bool
	lstrip_blocks         bool
	trim_blocks           bool
	custom_syntax         bool
	undefined             string
}

// settings_of reads a test's settings: the lexer's inputs hold them at the
// top, the templates' under "$settings".
fn settings_of(doc json2.Any, nested bool) Settings {
	mut s := Settings{}
	if doc !is map[string]json2.Any {
		return s
	}
	mut fields := (doc as map[string]json2.Any).clone()
	if nested {
		inner := fields['\$settings'] or { return s }
		if inner !is map[string]json2.Any {
			return s
		}
		fields = (inner as map[string]json2.Any).clone()
	}
	for key, value in fields {
		match key {
			'keep_trailing_newline' { s.keep_trailing_newline = value.bool() }
			'lstrip_blocks' { s.lstrip_blocks = value.bool() }
			'trim_blocks' { s.trim_blocks = value.bool() }
			'markers', 'line_statement_prefix', 'line_comment_prefix' { s.custom_syntax = value !is json2.Null }
			'undefined' { s.undefined = value.str() }
			else {}
		}
	}
	return s
}

fn test_lexer_snapshots() {
	dir := os.join_path(@DIR, 'testdata')
	mut checked := 0
	mut failures := []string{}
	for name in os.ls(os.join_path(dir, 'lexer-inputs')) or { panic(err) } {
		if !name.ends_with('.txt') {
			continue
		}
		contents := os.read_file(os.join_path(dir, 'lexer-inputs', name)) or { panic(err) }
		parts := contents.split_nth('\n---\n', 2)
		settings := settings_of(json2.decode[json2.Any](parts[0]) or { panic(err) }, false)
		if settings.custom_syntax {
			continue
		}
		source := parts[1]
		tokens := tokenize(source, false, WhitespaceConfig{
			keep_trailing_newline: settings.keep_trailing_newline
			lstrip_blocks:         settings.lstrip_blocks
			trim_blocks:           settings.trim_blocks
		}) or { panic('${name}: ${err.msg()}') }
		mut out := []string{}
		for tok in tokens {
			out << tok.token.debug()
			out << '  ' + debug_str(source[tok.span.start_offset..tok.span.end_offset])
		}
		got := out.join('\n')
		want := snapshot_body(os.join_path(dir, 'snapshots', 'test_lexer__lexer@${name}.snap'))
		if got != want {
			failures << '${name}:\n--- got\n${got}\n--- want\n${want}'
		}
		checked++
	}
	assert failures.len == 0, failures.join('\n\n')
	assert checked >= 18, 'checked ${checked} lexer snapshots'
}
