// Module assets serves the files packages publish, such as a package's
// stylesheet, at /vendor/<namespace>/<name>, as the Go port's
// routing.Router.Assets and view.VendorAsset: a provider registers them
// with app.assets, and views link them with vendor_asset.
module assets

import context
import hash.fnv1a
import os
import sync
import net.http.mime
import laravel.urls
import laravel.web

const assets_key = 'laravel.assets'

// prefix is the path packages' assets are served under.
pub const prefix = '/vendor/'

// Assets are packages' files, by namespace, and the application's own
// copies of them in public/vendor, which take their place.
@[heap]
pub struct Assets {
	namespaces map[string]map[string]string
	// hashes are the hashes of the packages' files, which never change
	// while the application runs, by namespace/name.
	hashes map[string]string
	// public is the application's public directory, whose
	// vendor/<namespace> holds its own copies.
	public string
mut:
	mu &sync.Mutex = sync.new_mutex()
	// overrides are the hashes of the application's own copies, by path,
	// with the size and time they were hashed at.
	overrides map[string]Own
}

struct Own {
	size     u64
	modified i64
	hash     string
}

// new returns the assets of namespaces, files by their paths inside the
// namespace (as `$embed_file` gives them), overridden by the copies in
// public/vendor/<namespace>.
pub fn new(namespaces map[string]map[string]string, public string) &Assets {
	mut hashes := map[string]string{}
	for namespace, files in namespaces {
		for name, contents in files {
			hashes['${namespace}/${name}'] = hash_of(contents)
		}
	}
	return &Assets{
		namespaces: namespaces.clone()
		hashes:     hashes
		public:     public
	}
}

// with_assets returns a copy of ctx whose application serves a.
pub fn with_assets(ctx context.Context, a &Assets) context.Context {
	return context.with_value(ctx, assets_key, context.Any(a))
}

// from returns the assets of the application ctx carries.
pub fn from(ctx context.Context) ?&Assets {
	v := ctx.value(assets_key)?
	if v is &Assets {
		return v
	}
	return none
}

// url returns the URL of a file a package publishes under namespace, as
// the vendor_asset view function does: vendor_asset('inspire',
// 'inspire.css'). A file that exists gets its content's hash (?id=...),
// so browsers fetch it again only when it changes. During a request the
// URL starts at the request's host, and at APP_URL otherwise.
pub fn url(ctx context.Context, namespace string, name string) string {
	trimmed := name.trim_left('/')
	link := urls.to(ctx, 'vendor/${namespace}/${trimmed}')
	if mut a := from(ctx) {
		if id := a.hash(namespace, trimmed) {
			return link + '?id=' + id
		}
	}
	return link
}

// hash returns the hash of the file served at /vendor/<namespace>/<name>,
// the application's own copy's when it has one, or none when there is no
// such file.
pub fn (mut a Assets) hash(namespace string, name string) ?string {
	if own := a.override(namespace, name) {
		return own
	}
	return a.hashes['${namespace}/${name}'] or { return none }
}

// override returns the hash of the application's own copy of a package's
// file, which it hashes again when the file changes.
fn (mut a Assets) override(namespace string, name string) ?string {
	if a.public == '' || !valid_path(name) || !valid_path(namespace) {
		return none
	}
	path := os.join_path(a.public, 'vendor', namespace, name.replace('/', os.path_separator))
	if !os.is_file(path) {
		return none
	}
	size := os.file_size(path)
	modified := os.file_last_mod_unix(path)
	a.mu.lock()
	cached := a.overrides[path] or { Own{} }
	a.mu.unlock()
	if cached.hash != '' && cached.size == size && cached.modified == modified {
		return cached.hash
	}
	contents := os.read_file(path) or { return none }
	hash := hash_of(contents)
	a.mu.lock()
	a.overrides[path] = Own{
		size:     size
		modified: modified
		hash:     hash
	}
	a.mu.unlock()
	return hash
}

// read returns the contents of a package's file.
fn (a &Assets) read(namespace string, name string) ?string {
	if namespace !in a.namespaces || !valid_path(name) {
		return none
	}
	return a.namespaces[namespace][name] or { return none }
}

// serve answers a GET or HEAD request for a package's file, or returns
// none when the request names none. The application's own copies are in
// the public directory, which answers first. A request whose id is the
// file's hash may keep it for a year; others check again each time.
pub fn (a &Assets) serve(r &web.Request) ?web.Response {
	if r.method !in ['GET', 'HEAD'] || !r.path.starts_with(prefix) {
		return none
	}
	rest := r.path[prefix.len..]
	namespace := rest.all_before('/')
	name := if rest.contains('/') { rest.all_after('/') } else { '' }
	contents := a.read(namespace, name)?
	hash := a.hashes['${namespace}/${name}'] or { hash_of(contents) }
	cache_control := if r.query_value('id') == hash {
		'public, max-age=31536000, immutable'
	} else {
		'no-cache'
	}
	etag := '"${hash}"'
	if r.header_value('If-None-Match').split(',').any(it.trim_space() == etag) {
		return web.Response{
			status: 304
		}.with_header('ETag', etag).with_header('Cache-Control', cache_control)
	}
	ext := os.file_ext(name).trim_left('.').to_lower()
	mut content_type := mime.get_content_type(mime.get_mime_type(ext))
	if content_type == '' {
		content_type = 'application/octet-stream'
	}
	return web.Response{
		body: contents
	}.with_header('Content-Type', content_type).with_header('ETag', etag).with_header('Cache-Control',
		cache_control)
}

// valid_path reports whether path names a file inside a namespace: no
// empty, . or .. segment, and nothing that could climb out of a
// directory.
pub fn valid_path(path string) bool {
	if path == '' || path.contains('\\') || path.contains('\0') || path.contains(':') {
		return false
	}
	for part in path.split('/') {
		if part == '' || part == '.' || part == '..' {
			return false
		}
	}
	return true
}

fn hash_of(contents string) string {
	return '${fnv1a.sum64(contents.bytes()):016x}'
}
