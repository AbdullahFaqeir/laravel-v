module web

// Detected is a file's media type and extension read from its contents.
struct Detected {
	mime      string
	extension string
}

// detect_file reads a file's type from its contents. Until the port of
// gabriel-vasile/mimetype (which the Go port uses) lands, every file reads
// as application/octet-stream with no extension, Go's answer for a file it
// can't read.
fn detect_file(path string) Detected {
	return Detected{
		mime:      'application/octet-stream'
		extension: ''
	}
}
