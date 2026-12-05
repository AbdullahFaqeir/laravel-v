module mimetype

import compress.gzip
import encoding.hex
import os

// The vectors are made by tools/mimetype/vectors_test.go from Go's mimetype
// v1.4.16: its own test inputs, every string literal in its tests, a few
// more, and prefixes of all of them. Each line holds what Detect answers and
// what every detector of the tree answers with the limits 0, the input's
// length and 4096. MIMETYPE_VECTORS names another file of the same form, such
// as one made over a directory of real files with VEC_DIR.

fn bit_set(nodes []&Mime, input []u8, limit u32) string {
	mut b := []u8{len: (nodes.len + 7) / 8}
	for i, n in nodes {
		if n.detector(input, limit) {
			b[i / 8] |= u8(1) << (i % 8)
		}
	}
	return b.hex()
}

fn test_the_tree_is_gos() {
	mut want := os.read_file(os.join_path(@VMODROOT, 'mimetype', 'testdata', 'nodes.txt'))!
	mut got := []string{}
	for m in root.flatten() {
		got << '${m.name} ${m.ext}'
	}
	assert got.join('\n') + '\n' == want
}

fn test_vectors() {
	path := os.getenv_opt('MIMETYPE_VECTORS') or {
		os.join_path(@VMODROOT, 'mimetype', 'testdata', 'vectors.tsv.gz')
	}
	raw := os.read_bytes(path)!
	text := if path.ends_with('.gz') { gzip.decompress(raw)!.bytestr() } else { raw.bytestr() }
	nodes := root.flatten()
	mut inputs := [][]u8{}
	mut failures := 0
	mut count := 0
	for l in text.split_into_lines() {
		f := l.split('\t')
		assert f.len == 7, l
		input := if f[1].starts_with('@') {
			at := f[1][1..].split(':')
			inputs[at[0].int()][..at[1].int()]
		} else {
			hex.decode(f[1])!
		}
		inputs << input
		m := detect(input)
		got := [m.str(), m.extension(), bit_set(nodes, input, 0), bit_set(nodes, input, u32(input.len)),
			bit_set(nodes, input, 4096)]
		if got != f[2..] {
			failures++
			if failures <= 20 {
				eprintln('${f[0]} ${f[1]}: got ${got[..2]}, want ${f[2..4]}')
				for k, lim in ['0', 'len', '4096'] {
					if got[2 + k] != f[4 + k] {
						g := hex.decode(got[2 + k])!
						w := hex.decode(f[4 + k])!
						for i, n in nodes {
							gb := (g[i / 8] >> (i % 8)) & 1
							wb := (w[i / 8] >> (i % 8)) & 1
							if gb != wb {
								eprintln('    limit ${lim}: ${n.name} ${n.ext} got ${gb} want ${wb}')
							}
						}
					}
				}
			}
		}
		count++
	}
	assert failures == 0, '${failures} of ${count} vectors differ'
	assert count > 1000
}

fn test_detect_file() {
	dir := os.join_path(os.temp_dir(), 'mimetype_test_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	png := os.join_path(dir, 'a')
	os.write_file_array(png, [u8(0x89), `P`, `N`, `G`, `\r`, `\n`, 0x1a, `\n`])!
	m := detect_file(png)!
	assert m.str() == 'image/png'
	assert m.extension() == '.png'
	assert (m.parent() or { panic('no parent') }).str() == 'application/octet-stream'
	big := os.join_path(dir, 'b.txt')
	os.write_file(big, 'x'.repeat(10000) + '\x00')!
	assert detect_file(big)!.str() == 'text/plain; charset=utf-8'
	if _ := detect_file(os.join_path(dir, 'missing')) {
		assert false, 'a missing file was detected'
	}
	if _ := detect_file(dir) {
		assert false, 'a directory was detected'
	}
}

// From Go's TestIs, TestLookup and TestEqualsAny.
fn test_is_lookup_and_equals_any() {
	text := detect('hi'.bytes())
	assert text.str() == 'text/plain; charset=utf-8'
	assert text.is_type('text/plain')
	assert text.is_type('TEXT/plain; charset=x')
	assert !text.is_type('')
	gz := lookup('application/gzip') or { panic('no gzip') }
	assert gz.is_type('application/x-gzip')
	assert gz.is_type('APPLICATION/X-GZIP')
	csv_node := lookup('text/csv') or { panic('no csv') }
	assert csv_node.extension() == '.csv'
	assert csv_node.is_type('TEXT/CSV')
	assert (lookup('Application/Zip; x=y') or { panic('no zip') }).extension() == '.zip'
	assert (lookup('application/x-zip') or { panic('no zip alias') }).str() == 'application/zip'
	if _ := lookup('') {
		assert false
	}
	if _ := lookup('application/nope') {
		assert false
	}
	assert (lookup('application/octet-stream') or { panic('no root') }).extension() == ''
	assert equals_any('application/json; charset=utf-8', 'text/plain', 'APPLICATION/json')
	assert !equals_any('application/json', 'text/plain')
	assert !equals_any('', 'text/plain')
	// A charset copy keeps the hierarchy as copies.
	html_doc := detect('<html><head><meta charset="ISO-8859-1">'.bytes())
	assert html_doc.str() == 'text/html; charset=ISO-8859-1'
	assert (html_doc.parent() or { panic('') }).str() == 'text/plain'
}
