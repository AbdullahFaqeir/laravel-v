module storage

import context
import crypto.rand
import io
import net.http.mime as types
import os
import time

// Local keeps files in a directory. Each operation checks that the path,
// symbolic links included, stays inside it.
@[heap]
struct Local {
	root   string
	mount  string
	public bool
}

// inside returns the full path of name, failing when a symbolic link would
// take it out of the root.
fn (l &Local) inside(op string, name string) !string {
	full := os.join_path(l.root, name)
	root := os.real_path(l.root)
	// The deepest part of the path that exists decides where it leads.
	mut existing := full
	for !os.exists(existing) && existing != l.root && existing.len > l.root.len {
		existing = os.dir(existing)
	}
	if os.exists(existing) {
		real := os.real_path(existing)
		if real != root && !real.starts_with(root + '/') {
			return PathError{
				op:     op
				path:   name
				reason: 'path escapes from parent'
			}
		}
	}
	return full
}

fn (mut l Local) open_file(_ context.Context, name string) !&File {
	full := l.inside('open', name)!
	if !os.exists(full) || !os.is_file(full) || os.is_dir(full) {
		return not_exist('open', name)
	}
	file := os.open(full) or { return not_exist('open', name) }
	return &File{
		Metadata: local_metadata(name, full)
		path:     name
		content:  &FileContent{
			file: file
		}
	}
}

fn (mut l Local) stat(_ context.Context, name string) !Metadata {
	full := l.inside('stat', name)!
	if !os.exists(full) || os.is_dir(full) || !os.is_file(full) {
		return not_exist('stat', name)
	}
	return local_metadata(name, full)
}

fn local_metadata(name string, full string) Metadata {
	return Metadata{
		size:          i64(os.file_size(full))
		content_type:  content_type(name)
		last_modified: time.unix(os.file_last_mod_unix(full))
	}
}

// content_type returns the type a name's extension gives, or empty, as
// Go's mime.TypeByExtension does: text types say they're UTF-8.
fn content_type(name string) string {
	base := name.all_after_last('/')
	dot := base.last_index('.') or { return '' }
	found := types.get_mime_type(base[dot + 1..].to_lower())
	if found == '' {
		return ''
	}
	if found.starts_with('text/') && !found.contains('charset') {
		return found + '; charset=utf-8'
	}
	return found
}

// random_text returns 26 random base32 characters, as Go's rand.Text does.
fn random_text() string {
	alphabet := 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
	bytes := rand.bytes(26) or { []u8{len: 26} }
	return bytes.map(alphabet[it % 32]).bytestr()
}

// write writes to a temporary file beside the destination and renames it
// into place once r ends, so readers never see half a file. Files stay
// readable only by the application's user unless the disk is public.
fn (mut l Local) write(ctx context.Context, name string, mut r io.Reader) ! {
	full := l.inside('write', name)!
	os.mkdir_all(os.dir(full))!
	if os.is_dir(full) {
		return PathError{
			op:     'write'
			path:   name
			reason: 'is a directory'
		}
	}
	temporary := os.join_path(os.dir(full), temporary_prefix + random_text())
	mut file := os.open_file(temporary, 'w', 0o600)!
	mut failed := ?IError(none)
	mut buf := []u8{len: 64 * 1024}
	for {
		n := read_some(mut r, mut buf) or {
			failed = err
			break
		}
		if n < 0 {
			break
		}
		file.write(buf[..n]) or {
			failed = err
			break
		}
	}
	if failed == none {
		mut cx := ctx
		if cx.err() !is none {
			failed = cx.err()
		}
	}
	file.close()
	if f := failed {
		os.rm(temporary) or {}
		return f
	}
	if l.public {
		os.chmod(temporary, 0o644) or {}
	}
	os.rename(temporary, full) or {
		os.rm(temporary) or {}
		return err
	}
}

fn (mut l Local) delete(_ context.Context, name string) ! {
	full := l.inside('delete', name)!
	if !os.exists(full) && !os.is_link(full) {
		return
	}
	if os.is_dir(full) && !os.is_link(full) {
		return PathError{
			op:     'delete'
			path:   name
			reason: 'is a directory: use delete_directory'
		}
	}
	os.rm(full)!
}

// rename moves a file within the disk.
fn (mut l Local) rename(name string, destination string) ! {
	full := l.inside('rename', name)!
	target := l.inside('rename', destination)!
	if !os.exists(full) || !os.is_file(full) || os.is_dir(full) {
		return not_exist('rename', name)
	}
	os.mkdir_all(os.dir(target))!
	os.rename(full, target)!
}

fn (mut l Local) list(_ context.Context, directory string, recursive bool, directories bool) ![]string {
	if !os.is_dir(l.root) {
		return []string{}
	}
	mut out := []string{}
	mut pending := [directory]
	for pending.len > 0 {
		dir := pending[0]
		pending = pending[1..].clone()
		full := l.inside('list', dir)!
		if !os.is_dir(full) {
			continue
		}
		mut entries := os.ls(full)!
		entries.sort()
		for entry in entries {
			path := if dir == '' { entry } else { dir + '/' + entry }
			entry_full := os.join_path(full, entry)
			if entry.starts_with(temporary_prefix) || os.is_link(entry_full) {
				continue
			}
			is_dir := os.is_dir(entry_full)
			if is_dir && recursive {
				pending << path
			}
			if is_dir == directories && (is_dir || os.is_file(entry_full)) {
				out << path
			}
		}
	}
	return out
}

fn (mut l Local) make_directory(_ context.Context, name string) ! {
	full := l.inside('mkdir', name)!
	os.mkdir_all(full)!
}

fn (mut l Local) directory_exists(_ context.Context, name string) !bool {
	full := l.inside('stat', name)!
	return os.is_dir(full)
}

fn (mut l Local) delete_directory(_ context.Context, name string) ! {
	full := l.inside('delete', name)!
	if !os.exists(full) {
		return
	}
	os.rmdir_all(full)!
}

// same_file tells whether name on l and destination on other are one
// file, so copying or moving it there would destroy it.
fn (l &Local) same_file(name string, other &Local, destination string) bool {
	a := os.join_path(l.root, name)
	b := os.join_path(other.root, destination)
	if !os.exists(a) || !os.exists(b) {
		return false
	}
	return os.real_path(a) == os.real_path(b)
}

// same_root tells whether l and other keep their files in one directory.
fn (l &Local) same_root(other &Local) bool {
	if os.exists(l.root) && os.exists(other.root) {
		return os.real_path(l.root) == os.real_path(other.root)
	}
	return os.norm_path(l.root) == os.norm_path(other.root)
}
