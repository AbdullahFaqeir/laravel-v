module regexp

import encoding.hex
import os

// The vectors come from Go 1.27's regexp: each line holds a pattern, then
// Go's compile error or -, then inputs with whether each matches.
fn vectors_path() string {
	return os.getenv_opt('REGEXP_VECTORS') or { os.join_path(@DIR, 'testdata', 'vectors.txt') }
}

fn unhex_text(s string) string {
	return hex.decode(s) or { panic(err) }.bytestr()
}

fn test_go_vectors() {
	lines := os.read_lines(vectors_path()) or { panic(err) }
	mut patterns := 0
	mut matches := 0
	mut failures := []string{}
	for line in lines {
		parts := line.split('\t')
		pattern := unhex_text(parts[0])
		patterns++
		re := compile(pattern) or {
			got := err.msg()
			if parts[1] == '-' {
				failures << 'compile ${pattern}: unexpected error ${got}'
			} else if got != unhex_text(parts[1]) {
				failures << 'compile ${pattern}: error ${got}, Go says ${unhex_text(parts[1])}'
			}
			continue
		}
		if parts[1] != '-' {
			failures << 'compile ${pattern}: no error, Go says ${unhex_text(parts[1])}'
			continue
		}
		if parts[2] == '' {
			continue
		}
		for item in parts[2].split(',') {
			kv := item.split(':')
			input := unhex_text(kv[0])
			want := kv[1] == '1'
			matches++
			if re.match_string(input) != want {
				failures << 'match ${pattern} on ${input.bytes()}: got ${!want}'
			}
		}
	}
	for f in failures#[..20] {
		eprintln(f)
	}
	eprintln('${patterns} patterns, ${matches} matches, ${failures.len} failures')
	assert failures.len == 0
}

fn test_api() {
	re := must_compile(r'\A\p{L}+\z')
	assert re.str() == r'\A\p{L}+\z'
	assert re.match_string('héllo')
	assert !re.match_string('héllo1')
	if _ := compile('a**') {
		assert false
	} else {
		assert err is SyntaxError
		e := err as SyntaxError
		assert e.code == 'invalid nested repetition operator'
		assert e.expr == '**'
	}
}
