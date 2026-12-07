// Vectors from Go 1.24's compress/flate and compress/gzip readers
// (tools/flate/gen.go): DEFLATE and gzip data at every level, with
// truncations, flipped bytes, two members and broken headers, and what Go
// reads from each, or its error.
module flate

import compress.gzip
import encoding.hex
import io
import os

struct Chunks {
mut:
	data []u8
	step int
}

// read hands out at most step bytes at a time, as a network would.
fn (mut c Chunks) read(mut buf []u8) !int {
	if c.data.len == 0 {
		return io.Eof{}
	}
	n := copy(mut buf, c.data[..if c.step < c.data.len { c.step } else { c.data.len }])
	c.data = c.data[n..]
	return n
}

fn read_all(mut r io.Reader) ![]u8 {
	mut out := []u8{}
	mut buf := []u8{len: 1000}
	for {
		n := r.read(mut buf) or {
			if is_eof(err) {
				return out
			}
			return err
		}
		out << buf[..n]
	}
	return out
}

fn test_go_vectors() {
	raw := gzip.decompress(os.read_bytes(os.join_path(@DIR, 'testdata', 'cases.tsv.gz'))!)!
	mut count := 0
	for i, line in raw.bytestr().split_into_lines() {
		parts := line.split('\t')
		kind, input, want := parts[0], hex.decode(parts[1])!, parts[2]
		step := [1, 7, 4096][i % 3]
		mut src := &Chunks{
			data: input
			step: step
		}
		mut got := ''
		if kind == 'gzip' {
			mut z := new_gzip_reader(src) or {
				got = 'ERR:' + (if is_eof(err) { 'EOF' } else { err.msg() })
				assert got == want, 'case ${i}'
				count++
				continue
			}
			got = if out := read_all(mut z) { hex.encode(out) } else { 'ERR:' + err.msg() }
		} else {
			mut f := new_reader(src)
			got = if out := read_all(mut f) { hex.encode(out) } else { 'ERR:' + err.msg() }
		}
		assert got == want, 'case ${i} (${kind}, step ${step}): ${got#[..80]} != ${want#[..80]}'
		count++
	}
	assert count > 300
}
