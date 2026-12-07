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
	markers               []string
	line_statement_prefix ?string
	line_comment_prefix   ?string
}

// syntax builds the settings' syntax, as the Rust harness's into_configs.
fn (s Settings) syntax() SyntaxConfig {
	mut b := SyntaxConfig.builder()
	if s.markers.len == 6 {
		b = b.block_delimiters(s.markers[0], s.markers[1])
			.variable_delimiters(s.markers[2], s.markers[3])
			.comment_delimiters(s.markers[4], s.markers[5])
	}
	if p := s.line_statement_prefix {
		b = b.line_statement_prefix(p)
	}
	if p := s.line_comment_prefix {
		b = b.line_comment_prefix(p)
	}
	return b.build() or { panic(err) }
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
			'markers' {
				if value is []json2.Any {
					s.markers = value.map(it.str())
					s.custom_syntax = true
				}
			}
			'line_statement_prefix' {
				if value !is json2.Null {
					s.line_statement_prefix = value.str()
					s.custom_syntax = true
				}
			}
			'line_comment_prefix' {
				if value !is json2.Null {
					s.line_comment_prefix = value.str()
					s.custom_syntax = true
				}
			}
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
		source := parts[1]
		tokens := tokenize(source, false, settings.syntax(), WhitespaceConfig{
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
	assert checked >= 22, 'checked ${checked} lexer snapshots'
}

fn single_ident(s string, unicode bool) bool {
	mut t := new_tokenizer(s, '<string>', true, SyntaxConfig{}, WhitespaceConfig{})
	t.unicode = unicode
	mut tokens := []TokenAt{}
	for {
		tok, ok := t.next_token() or { return false }
		if !ok {
			break
		}
		tokens << tok
	}
	return tokens.len == 1 && tokens[0].token.kind == .ident && tokens[0].token.text == s
}

// test_basic_identifiers is lexer.rs's, with and without unicode.
fn test_basic_identifiers() {
	for unicode in [false, true] {
		for s in ['foo_bar_baz', '_foo_bar_baz', '_42world', '_world42', 'world42'] {
			assert single_ident(s, unicode), s
		}
		assert !single_ident('42world', unicode)
	}
	for s in ['foo', 'föö', 'き', '_', 'ᢅ', 'ᢆ', '℘', '℮', 'a·'] {
		assert single_ident(s, true), s
	}
	for s in ['1a', 'a-', '🐍a', 'a🐍🐍', '·'] {
		assert !single_ident(s, true), s
	}
	assert !single_ident('föö', false)
}

fn test_is_basic_tag() {
	n, ws := skip_basic_tag(' raw %}', 'raw', '%}', false) or { panic('none') }
	assert n == 7 && ws == .default
	assert skip_basic_tag(' raw %}', 'endraw', '%}', false) == none
	n2, ws2 := skip_basic_tag('  raw  %}', 'raw', '%}', false) or { panic('none') }
	assert n2 == 9 && ws2 == .default
	n3, ws3 := skip_basic_tag('  raw  -%}', 'raw', '%}', false) or { panic('none') }
	assert n3 == 10 && ws3 == .remove
	n4, ws4 := skip_basic_tag('  raw  +%}', 'raw', '%}', false) or { panic('none') }
	assert n4 == 10 && ws4 == .preserve
}

fn test_syntax_config_validation() {
	SyntaxConfig.builder().build() or { panic(err) }
	for b in [
		SyntaxConfig.builder().block_delimiters('', '}'),
		SyntaxConfig.builder().variable_delimiters('{%', '%}'),
		SyntaxConfig.builder().line_statement_prefix('{#'),
		SyntaxConfig.builder().line_statement_prefix('#').line_comment_prefix('#'),
	] {
		b.build() or {
			e := as_template_error(err)
			assert e.kind == .invalid_delimiter
			assert e.kind.description() == 'invalid custom delimiters'
			continue
		}
		assert false, 'built'
	}
	c := SyntaxConfig.builder().line_comment_prefix('##').build()!
	assert c.line_statement() == none
	assert c.line_comment()? == '##'
	bs, be := c.block_delimiters()
	assert bs == '{%' && be == '%}'
}

// The XID tables answer as unicode-ident 1.0.18 does for a sample of code
// points, from Unicode 16.0.0's DerivedCoreProperties.
fn test_xid_tables() {
	assert is_xid_start(`ä`) && is_xid_start(`き`) && is_xid_start(`α`)
	assert !is_xid_start(`·`) && is_xid_continue(`·`)
	assert !is_xid_start(`0`) && is_xid_continue(`0`)
	assert !is_xid_start(`🐍`) && !is_xid_continue(`🐍`)
	assert is_xid_start(rune(0x1885)) && is_xid_start(rune(0x2118)) && is_xid_start(rune(0x212e))
	assert is_xid_continue(rune(0x0300)) && !is_xid_start(rune(0x0300))
	assert is_xid_start(rune(0x20000)) && !is_xid_start(rune(0x10ffff))
	// Unicode 16 added Garay (U+10D4A..) letters.
	assert is_xid_start(rune(0x10d4a))
}

fn test_fold_case() {
	assert fold_case('Straße') == 'strasse'.runes()
	assert compare_folded('ÄRGER', 'ärger') == 0
	assert compare_folded('a', 'B') < 0
	assert compare_folded('ΣΑΣ', 'σας') == 0
}
