module web

import laravel.mimetype

// Detected is a file's media type and extension read from its contents.
struct Detected {
	mime      string
	extension string
}

// detect_file reads a file's type from its first bytes, as the Go port does
// with gabriel-vasile/mimetype: a file that can't be read is
// application/octet-stream with no extension.
fn detect_file(path string) Detected {
	m := mimetype.detect_file(path) or {
		return Detected{
			mime:      'application/octet-stream'
			extension: ''
		}
	}
	return Detected{
		mime:      m.str()
		extension: m.extension()
	}
}
