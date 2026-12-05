module view

import encoding.utf8
import os

// Source is where views live: a directory, or files embedded in the
// binary by their paths inside it (as `$embed_file` gives them).
pub type Source = Embedded | string

// Embedded are view files kept in the binary, by their paths such as
// users/index.html. dir is where they came from, for messages and, in
// debug mode, for reading them from disk when it is there.
pub struct Embedded {
pub:
	dir   string
	files map[string]string
}

// ViewFile is a view's file: its path, for messages, and its contents.
pub struct ViewFile {
pub:
	path      string
	extension string
	embedded  ?string
}

// contents reads the file, from the binary when it's embedded.
pub fn (f ViewFile) contents() !string {
	if text := f.embedded {
		return text
	}
	text := os.read_file(f.path)!
	if !utf8.validate_str(text) {
		return error('stream did not contain valid UTF-8')
	}
	return text
}

// ViewError is why a view can't be found.
pub struct ViewError {
	Error
pub:
	kind      ViewErrorKind
	name      string
	namespace string
	tried     []string
}

pub enum ViewErrorKind {
	not_found
	invalid_name
	unknown_namespace
}

pub fn (e ViewError) msg() string {
	return match e.kind {
		.not_found { 'the view `${e.name}` doesn\'t exist: there\'s no ${list(e.tried)}' }
		.invalid_name { '`${e.name}` isn\'t a view name: names are like `users.index`' }
		.unknown_namespace { 'the view `${e.name}` is in the namespace `${e.namespace}`, which isn\'t registered' }
	}
}

fn list(paths []string) string {
	return match paths.len {
		0 { 'file for it' }
		1 { paths[0] }
		else { paths[..paths.len - 1].join(', ') + ' or ' + paths.last() }
	}
}

// Finder finds view files by name. Names use dots for directories and
// leave out the extension: users.index is users/index.html. A name may
// also be a path with its extension, such as users/index.html. Views in a
// namespace, such as a package's, are named like billing::invoice, and an
// application overrides them with its own files in views/vendor/billing.
@[heap]
pub struct Finder {
pub:
	app        Source
	namespaces map[string]Source
	extensions []string = ['html']
	debug      bool
}

// find finds a view's file with one of the finder's extensions.
pub fn (f &Finder) find(name string) !ViewFile {
	return f.find_with(name, f.extensions)
}

// find_with finds a view's file with one of the given extensions.
pub fn (f &Finder) find_with(name string, extensions []string) !ViewFile {
	locations, view_name := f.locations(name)!
	mut candidates := [][]string{}
	mut explicit := false
	for extension in extensions {
		suffix := '.' + extension
		if view_name.ends_with(suffix) {
			stem := view_name[..view_name.len - suffix.len]
			relative := relative_path(stem, `/`) or { return invalid_name(name) }
			candidates << [relative + suffix, extension]
			explicit = true
			break
		}
	}
	if !explicit {
		relative := relative_path(view_name, `.`) or { return invalid_name(name) }
		for extension in extensions {
			candidates << [relative + '.' + extension, extension]
		}
	}
	mut tried := []string{}
	for location in locations {
		for candidate in candidates {
			relative, extension := candidate[0], candidate[1]
			match location {
				string {
					path := os.join_path(location, relative)
					if os.is_file(path) {
						return ViewFile{
							path:      path
							extension: extension
						}
					}
					tried << path
				}
				Embedded {
					path := os.join_path(location.dir, relative)
					if text := location.files[relative] {
						return ViewFile{
							path:      path
							extension: extension
							embedded:  text
						}
					}
					tried << path
				}
			}
		}
	}
	return ViewError{
		kind:  .not_found
		name:  name
		tried: tried
	}
}

fn invalid_name(name string) IError {
	return ViewError{
		kind: .invalid_name
		name: name
	}
}

// locations are where a name's view may be, in order, and the name
// without its namespace.
fn (f &Finder) locations(name string) !([]Source, string) {
	if !name.contains('::') {
		return [f.source(f.app)], name
	}
	namespace := name.all_before('::')
	view_name := name.all_after('::')
	source := f.namespaces[namespace] or {
		return ViewError{
			kind:      .unknown_namespace
			name:      name
			namespace: namespace
		}
	}
	return [f.source(f.overrides(namespace)), f.source(source)], view_name
}

// source is where a source's views are read from: in debug mode, embedded
// views are read from their directory when it is there, so an edit shows
// without a rebuild.
fn (f &Finder) source(s Source) Source {
	if s is Embedded {
		if f.debug && s.dir != '' && os.is_dir(s.dir) {
			return Source(s.dir)
		}
	}
	return s
}

// overrides are the application's views that replace a namespace's, in
// vendor/<namespace>: on disk, or among its embedded views.
fn (f &Finder) overrides(namespace string) Source {
	return match f.app {
		string {
			Source(os.join_path(f.app, 'vendor', namespace))
		}
		Embedded {
			prefix := 'vendor/${namespace}/'
			mut files := map[string]string{}
			for path, text in f.app.files {
				if path.starts_with(prefix) {
					files[path[prefix.len..]] = text
				}
			}
			Source(Embedded{
				dir:   os.join_path(f.app.dir, 'vendor', namespace)
				files: files
			})
		}
	}
}

fn (f &Finder) app_dir() string {
	return match f.app {
		string { f.app }
		Embedded { f.app.dir }
	}
}

// relative_path joins a name's parts, split on the separator, as a path.
// Every part must be a plain name: not empty, not starting with a dot, and
// without a slash, a backslash or a colon. A name then can't leave its
// directory, and each file has one name.
fn relative_path(name string, separator u8) ?string {
	parts := name.split(separator.ascii_str())
	for part in parts {
		if part == '' || part.starts_with('.') || part.contains_any('/\\:') {
			return none
		}
	}
	return parts.join('/')
}
