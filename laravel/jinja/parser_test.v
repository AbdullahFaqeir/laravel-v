// MiniJinja's parser snapshots (tests/test_parser.rs): the tree printed as
// Rust's {:#?} prints it.
module jinja

import os

fn test_parser_snapshots() {
	dir := os.join_path(@DIR, 'testdata')
	mut checked := 0
	mut failures := []string{}
	for name in os.ls(os.join_path(dir, 'parser-inputs')) or { panic(err) } {
		if !name.ends_with('.txt') {
			continue
		}
		source := os.read_file(os.join_path(dir, 'parser-inputs', name)) or { panic(err) }
		got := debug_parse(source, name)
		text := os.read_file(os.join_path(dir, 'snapshots', 'test_parser__parser@${name}.snap')) or {
			panic(err)
		}
		want := text.split_nth('\n---\n', 2)[1].trim_right('\n')
		if got != want {
			failures << '${name}:\n--- got\n${got}\n--- want\n${want}'
		}
		checked++
	}
	assert failures.len == 0, failures.join('\n\n')
	assert checked == 40
}
