module rule

import laravel.unicode
import laravel.validation

// file needs the field to be an upload.
pub const file = upload('file', fn (f validation.File) bool {
	return true
}, map[string]string{})

// image needs an uploaded JPEG, PNG, GIF, BMP or WebP file, read from what
// the file holds.
pub const image = upload('image', fn (f validation.File) bool {
	return f.content_type() in ['image/jpeg', 'image/png', 'image/gif', 'image/bmp', 'image/webp']
}, map[string]string{})

// mimes needs an upload whose format, read from what it holds, matches one
// of types: an extension such as pdf, a MIME type such as application/pdf,
// or a family such as video/*. jpg and jpeg both match JPEG files.
pub fn mimes(types ...string) Check {
	return upload('mimes', fn [types] (f validation.File) bool {
		extension := f.extension()
		detected := f.content_type()
		for want in types {
			if want.contains('/') {
				if matches_mime(want, detected) {
					return true
				}
			} else if same_extension(want, extension) {
				return true
			}
		}
		return false
	}, {
		'values': joined(types)
	})
}

// extensions needs an upload whose file name, as the client sent it, ends
// with one of extensions, such as extensions('csv'). The client picks the
// name, so add mimes when the file's real format matters.
pub fn extensions(wanted ...string) Check {
	return upload('extensions', fn [wanted] (f validation.File) bool {
		extension := path_ext(f.name()).trim_string_left('.')
		for want in wanted {
			if eq_fold(want, extension) {
				return true
			}
		}
		return false
	}, {
		'values': joined(wanted)
	})
}

fn upload(name string, passes fn (validation.File) bool, replace map[string]string) Check {
	return Check{
		name:    name
		passes:  fn [passes] (f validation.Field) bool {
			upload_file := f.file() or { return false }
			return passes(upload_file)
		}
		replace: fixed(replace)
	}
}

fn matches_mime(want string, detected string) bool {
	if detected == '' {
		return false
	}
	if want.ends_with('/*') {
		family := want[..want.len - 2]
		detected_family := detected.all_before('/')
		return detected.contains('/') && family != '' && eq_fold(detected_family, family)
	}
	return eq_fold(detected, want)
}

fn same_extension(a string, b string) bool {
	x := normalize_extension(a)
	return x != '' && x == normalize_extension(b)
}

fn normalize_extension(extension string) string {
	e := validation.go_to_lower(extension.trim_string_left('.'))
	return if e == 'jpeg' { 'jpg' } else { e }
}

// eq_fold compares text without regard to case, as Go's strings.EqualFold
// does with simple case folding.
fn eq_fold(a string, b string) bool {
	ra := validation.runes_of(a)
	rb := validation.runes_of(b)
	if ra.len != rb.len {
		return false
	}
	for i in 0 .. ra.len {
		if ra[i] == rb[i] {
			continue
		}
		if unicode.to_lower(ra[i]) != unicode.to_lower(rb[i])
			&& unicode.to_upper(ra[i]) != unicode.to_upper(rb[i]) {
			return false
		}
	}
	return true
}

// path_ext returns the extension of a slash-separated path, from its last
// dot, as Go's path.Ext does.
fn path_ext(p string) string {
	mut i := p.len - 1
	for i >= 0 && p[i] != `/` {
		if p[i] == `.` {
			return p[i..]
		}
		i--
	}
	return ''
}
