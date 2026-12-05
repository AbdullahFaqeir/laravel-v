// Module mimetype is a port of gabriel-vasile/mimetype v1.4.16, which the Go
// port of Laravel uses to read an upload's type from its bytes: the same
// detectors, in the same tree, give the same answers (see the vectors in
// testdata, made by tools/mimetype/vectors_test.go).
//
// Its MIT license, which covers this port, is in LICENSE.
//
// Go's SetLimit and Extend aren't ported: the read limit stays 4096 bytes and
// the tree can't be extended, which nothing in the framework needs.
module mimetype

import os
import laravel.mime as media

// read_limit is how many leading bytes detection reads, Go's default.
const read_limit = u32(4096)

// root is the tree's root, application/octet-stream, which every input
// matches.
const root = t_root()

// Mime is a file format: its media type, extension, aliases and place in the
// detection tree.
@[heap]
pub struct Mime {
	name      string
	aliases   []string
	ext       string
	detector  Detector = any_input
mut:
	children []&Mime
	up       &Mime = unsafe { nil }
}

fn any_input(_ []u8, _ u32) bool {
	return true
}

fn node(name string, ext string, detector Detector, children []&Mime, aliases []string) &Mime {
	mut m := &Mime{
		name:     name
		aliases:  aliases
		ext:      ext
		detector: detector
		children: children
	}
	for mut c in m.children {
		c.up = m
	}
	return m
}

// str is the media type, with a charset parameter for text formats when one
// was found, such as "text/plain; charset=utf-8".
pub fn (m &Mime) str() string {
	return m.name
}

// extension is the format's extension with its dot, such as ".png", or ""
// when it has none.
pub fn (m &Mime) extension() string {
	return m.ext
}

// parent is the format this one is a kind of, such as application/zip for a
// .docx, or none for the root.
pub fn (m &Mime) parent() ?&Mime {
	if isnil(m.up) {
		return none
	}
	return m.up
}

// is_type reports whether the format is the given media type or one of its
// aliases, ignoring parameters and case as Go's MIME.Is does.
pub fn (m &Mime) is_type(expected_mime string) bool {
	expected := media.media_type(expected_mime)
	if expected == media.media_type(m.name) {
		return true
	}
	return expected in m.aliases
}

// find descends from m to the deepest format whose detectors all match, and
// copies it with a charset for text, HTML and XML.
fn (m &Mime) find(input []u8, limit u32) &Mime {
	for c in m.children {
		if c.detector(input, limit) {
			return c.find(input, limit)
		}
	}
	head := input[..if input.len < 1024 { input.len } else { 1024 }]
	cs := match m.name {
		'text/plain' { from_plain(head) }
		'text/html' { from_html(head) }
		'text/xml' { from_xml(head) }
		else { '' }
	}
	if voidptr(m) == voidptr(root) || cs == '' {
		return m
	}
	return m.clone_hierarchy(cs)
}

fn (m &Mime) clone(charset string) &Mime {
	return &Mime{
		name:    if charset != '' { m.name + '; charset=' + charset } else { m.name }
		aliases: m.aliases
		ext:     m.ext
	}
}

fn (m &Mime) clone_hierarchy(charset string) &Mime {
	mut ret := m.clone(charset)
	mut last := ret
	mut p := m.up
	for !isnil(p) {
		mut p_clone := p.clone('')
		last.up = p_clone
		last = p_clone
		p = p.up
	}
	return ret
}

fn (m &Mime) lookup_in(name string) ?&Mime {
	if name == m.name || name in m.aliases {
		return m
	}
	for c in m.children {
		if found := c.lookup_in(name) {
			return found
		}
	}
	return none
}

// detect reads the format of the input from its first 4096 bytes.
pub fn detect(given []u8) &Mime {
	input := if given.len > int(read_limit) { given[..int(read_limit)] } else { given }
	return root.find(input, read_limit)
}

// detect_file reads the format of a file from its first 4096 bytes. It fails
// when the file can't be opened or read, as Go's DetectFile does.
pub fn detect_file(path string) !&Mime {
	mut f := os.open(path)!
	defer {
		f.close()
	}
	mut buf := []u8{len: int(read_limit)}
	mut n := 0
	for n < buf.len {
		got := f.read(mut buf[n..]) or {
			if err is os.Eof {
				break
			}
			return err
		}
		if got == 0 {
			break
		}
		n += got
	}
	return root.find(buf[..n], read_limit)
}

// lookup finds the format with the given media type or alias, ignoring
// parameters and case.
pub fn lookup(name string) ?&Mime {
	return root.lookup_in(media.media_type(name))
}

// equals_any reports whether s is any of the media types, ignoring
// parameters and case.
pub fn equals_any(s string, mimes ...string) bool {
	want := media.media_type(s)
	for m in mimes {
		if want == media.media_type(m) {
			return true
		}
	}
	return false
}

// flatten lists m and every format below it, depth first.
fn (m &Mime) flatten() []&Mime {
	mut out := [m]
	for c in m.children {
		out << c.flatten()
	}
	return out
}
