// Module vite renders the <script> and <link> tags that load assets from a
// Vite build, or from Vite's development server while it runs, as the Go
// port's vite package:
//
//	assets := vite.new('public')
//	tags := assets.tags(ctx, 'resources/css/app.css', 'resources/js/app.ts')!
//
// Production tags come from the build manifest at
// public/build/.vite/manifest.json or public/build/manifest.json. While the
// development server runs, it writes its URL to public/hot, and tags loads
// the entry points from that server. This module doesn't build assets or
// start the server.
module vite

import context
import hash.fnv1a
import os
import sync
import x.json2

$if linux {
	#include "@DIR/mtime.h"
}

fn C.laravel_vite_mtime(path &char, sec &i64, nsec &i64) int

// NoManifestError is a build manifest that can't be read.
pub struct NoManifestError {
	Error
pub:
	cause string
}

pub fn (e NoManifestError) msg() string {
	return "vite: the manifest can't be read: run `npm run build`, or `npm run dev` for the development server: ${e.cause}"
}

// is_no_manifest reports whether err is a manifest that can't be read.
pub fn is_no_manifest(err IError) bool {
	return err is NoManifestError
}

// Vite finds asset URLs and HTML tags for a public directory's Vite build.
// Keep a pointer: it caches the last manifest it read.
@[heap]
pub struct Vite {
pub mut:
	// public_dir is the directory the application serves public files from.
	public_dir string
	// build_dir is the build's directory inside public_dir, as Vite's
	// build.outDir. Leave it empty when the build is in public_dir itself.
	build_dir string
	// hot_file is where the development server writes its URL.
	hot_file string
	// cache keeps the first hot-file lookup and manifest read for the life
	// of the process, for production, where neither changes. Without it,
	// the hot file is read on every call and the manifest again whenever
	// its modification time changes.
	cache bool
mut:
	mu     &sync.Mutex = sync.new_mutex()
	hot    ?Hot
	loaded ?&Manifest
}

struct Hot {
	url string
	ok  bool
}

struct Chunk {
	file      string
	css       []string
	imports   []string
	integrity string // the file's Subresource Integrity hash, from plugins such as vite-plugin-manifest-sri
}

@[heap]
struct Manifest {
	path      string
	modified  Modified
	chunks    map[string]Chunk
	integrity map[string]string // each built file's integrity hash
	hash      string
}

struct Modified {
	sec  i64
	nsec i64
}

// new returns a Vite for public_dir, with the build in public_dir/build and
// the development server's hot file at public_dir/hot.
pub fn new(public_dir string) &Vite {
	return &Vite{
		public_dir: public_dir
		build_dir:  'build'
		hot_file:   os.join_path(public_dir, 'hot')
	}
}

const vite_key = 'laravel.vite'

const nonce_key = 'laravel.vite.nonce'

// with returns a copy of ctx whose application's assets are v.
pub fn with(ctx context.Context, v &Vite) context.Context {
	return context.with_value(ctx, vite_key, context.Any(v))
}

// from returns the application's Vite, for its public directory. It panics
// when ctx carries no application.
pub fn from(ctx context.Context) &Vite {
	if v := ctx.value(vite_key) {
		if v is &Vite {
			return v
		}
	}
	panic("vite.from needs the application's context: pass the request, or the context a job or command receives")
}

// with_csp_nonce returns a copy of ctx with a Content Security Policy
// nonce, which tags and react_refresh put on every tag they make.
pub fn with_csp_nonce(ctx context.Context, nonce string) context.Context {
	return context.with_value(ctx, nonce_key, context.Any(nonce))
}

// csp_nonce returns the nonce with_csp_nonce put in ctx, or ''.
pub fn csp_nonce(ctx context.Context) string {
	if v := ctx.value(nonce_key) {
		if v is string {
			return v
		}
	}
	return ''
}

// manifest_path returns the build's manifest: .vite/manifest.json in the
// build directory, or manifest.json there when only that one exists.
fn (v &Vite) manifest_path() string {
	build_path := os.join_path(v.public_dir, v.build_dir.trim('/'))
	current := os.join_path(build_path, '.vite', 'manifest.json')
	plugin := os.join_path(build_path, 'manifest.json')
	if !os.exists(current) && os.exists(plugin) {
		return plugin
	}
	return current
}

// hot_url returns the development server's URL, and whether it runs.
pub fn (mut v Vite) hot_url() (string, bool) {
	if !v.cache {
		return read_hot(v.hot_file)
	}
	v.mu.lock()
	defer {
		v.mu.unlock()
	}
	if h := v.hot {
		return h.url, h.ok
	}
	url, ok := read_hot(v.hot_file)
	v.hot = Hot{url, ok}
	return url, ok
}

// tags returns the HTML tags that load the entry points, such as
// "resources/js/app.tsx", with their stylesheets and the modules they
// import. While the development server runs, they load from it. Every tag
// carries ctx's CSP nonce and the manifest's integrity hash. A manifest
// that can't be read is a NoManifestError, and an entry it doesn't have is
// an error.
pub fn (mut v Vite) tags(ctx context.Context, entries ...string) !string {
	nonce := csp_nonce(ctx)
	url, ok := v.hot_url()
	if ok {
		mut tags := [script(url + '/@vite/client', '', nonce)]
		for entry in entries {
			if is_css(entry) {
				tags << stylesheet(url + '/' + entry, '', nonce)
			} else {
				tags << script(url + '/' + entry, '', nonce)
			}
		}
		return tags.join('\n')
	}
	m := v.load()!
	mut stylesheets := []string{}
	mut preloads := []string{}
	mut scripts := []string{}
	for entry in entries {
		c := m.chunks[entry] or {
			return error("vite: ${entry} isn't in the manifest ${m.path}: add it to the plugin's input and build again")
		}
		mut visited := map[string]bool{}
		collect(m.chunks, entry, mut visited, mut stylesheets, mut preloads)
		if is_css(c.file) {
			append_unique(mut stylesheets, c.file)
		} else {
			append_unique(mut scripts, c.file)
		}
	}
	mut tags := []string{}
	for file in stylesheets {
		tags << stylesheet(v.asset_url(file), m.integrity[file] or { '' }, nonce)
	}
	for file in preloads {
		if file !in scripts {
			tags << '<link rel="modulepreload" href="${escape(v.asset_url(file))}"' +
				attributes(m.integrity[file] or { '' }, nonce) + '>'
		}
	}
	for file in scripts {
		tags << script(v.asset_url(file), m.integrity[file] or { '' }, nonce)
	}
	return tags.join('\n')
}

// collect gathers the stylesheets and modules that key imports. Imported
// stylesheets come first at every depth, so a chunk's own styles win the
// cascade.
fn collect(chunks map[string]Chunk, key string, mut visited map[string]bool, mut stylesheets []string, mut preloads []string) {
	if visited[key] {
		return
	}
	visited[key] = true
	c := chunks[key] or { return }
	for imported in c.imports {
		if dependency := chunks[imported] {
			append_unique(mut preloads, dependency.file)
		}
		collect(chunks, imported, mut visited, mut stylesheets, mut preloads)
	}
	for css in c.css {
		append_unique(mut stylesheets, css)
	}
}

// react_refresh returns the module script that turns on React Fast Refresh
// while the development server runs, and '' otherwise. It goes before the
// tags, with ctx's CSP nonce.
pub fn (mut v Vite) react_refresh(ctx context.Context) string {
	url, ok := v.hot_url()
	if !ok {
		return ''
	}
	return '<script type="module"' + attributes('', csp_nonce(ctx)) + ">
import RefreshRuntime from '" + escape(url) + "/@react-refresh'
RefreshRuntime.injectIntoGlobalHook(window)
window.\$RefreshReg\$ = () => {}
window.\$RefreshSig\$ = () => (type) => type
window.__vite_plugin_react_preamble_installed__ = true
</script>"
}

// asset returns the public URL of an asset Vite processed, such as
// "resources/images/logo.png": the build's hashed file, or the development
// server's URL while it runs.
pub fn (mut v Vite) asset(path string) !string {
	trimmed := path.trim_string_left('/')
	url, ok := v.hot_url()
	if ok {
		return url + '/' + trimmed
	}
	m := v.load()!
	c := m.chunks[trimmed] or {
		return error("vite: ${trimmed} isn't in the manifest ${m.path}: add it to the plugin's assets and build again")
	}
	return v.asset_url(c.file)
}

// manifest_hash returns a hex hash of the build manifest, which changes
// with every build: an Inertia asset version.
pub fn (mut v Vite) manifest_hash() !string {
	return v.load()!.hash
}

fn (mut v Vite) load() !&Manifest {
	v.mu.lock()
	defer {
		v.mu.unlock()
	}
	if v.cache {
		if m := v.loaded {
			return m
		}
	}
	path := v.manifest_path()
	modified := modified_at(path) or { return NoManifestError{
		cause: err.msg()
	} }
	if m := v.loaded {
		if m.path == path && m.modified == modified {
			return m
		}
	}
	raw := os.read_bytes(path) or { return NoManifestError{
		cause: err.msg()
	} }
	chunks := parse_manifest(raw.bytestr()) or {
		return error("vite: ${path} isn't a Vite manifest: ${err.msg()}")
	}
	mut integrity := map[string]string{}
	for _, c in chunks {
		if c.integrity != '' {
			integrity[c.file] = c.integrity
		}
	}
	m := &Manifest{
		path:      path
		modified:  modified
		chunks:    chunks
		integrity: integrity
		hash:      '${fnv1a.sum64(raw):016x}'
	}
	v.loaded = m
	return m
}

// parse_manifest reads a manifest's chunks, as Go decodes them into its
// chunk struct: unknown keys are skipped, and a key of the wrong type or a
// document that isn't an object is an error.
fn parse_manifest(text string) !map[string]Chunk {
	doc := json2.decode[json2.Any](text)!
	if doc !is map[string]json2.Any {
		return error('the manifest is not a JSON object')
	}
	mut chunks := map[string]Chunk{}
	for key, value in doc as map[string]json2.Any {
		if value is json2.Null {
			chunks[key] = Chunk{}
			continue
		}
		if value !is map[string]json2.Any {
			return error('the chunk ${key} is not a JSON object')
		}
		fields := value as map[string]json2.Any
		chunks[key] = Chunk{
			file:      text_field(fields, key, 'file')!
			css:       list_field(fields, key, 'css')!
			imports:   list_field(fields, key, 'imports')!
			integrity: text_field(fields, key, 'integrity')!
		}
	}
	return chunks
}

fn text_field(fields map[string]json2.Any, key string, name string) !string {
	value := fields[name] or { return '' }
	if value is string {
		return value
	}
	if value is json2.Null {
		return ''
	}
	return error('the chunk ${key} has a ${name} that is not a string')
}

fn list_field(fields map[string]json2.Any, key string, name string) ![]string {
	value := fields[name] or { return []string{} }
	if value is json2.Null {
		return []string{}
	}
	if value !is []json2.Any {
		return error('the chunk ${key} has a ${name} that is not a list')
	}
	mut out := []string{}
	for item in value as []json2.Any {
		if item !is string {
			return error('the chunk ${key} has a ${name} that is not a list of strings')
		}
		out << item as string
	}
	return out
}

// asset_url returns a built file's URL. An empty build directory mustn't
// make //file, which a browser reads as a URL on another host.
fn (v &Vite) asset_url(file string) string {
	dir := v.build_dir.trim('/')
	if dir != '' {
		return '/' + dir + '/' + file
	}
	return '/' + file
}

fn read_hot(path string) (string, bool) {
	raw := os.read_file(path) or { return '', false }
	return raw.trim_space().trim_right('/'), true
}

// modified_at returns a file's modification time to the nanosecond, as
// Go's os.Stat does.
fn modified_at(path string) !Modified {
	$if linux {
		mut sec := i64(0)
		mut nsec := i64(0)
		if C.laravel_vite_mtime(&char(path.str), &sec, &nsec) != 0 {
			return error('stat ${path}: ${os.posix_get_error_msg(C.errno)}')
		}
		return Modified{sec, nsec}
	} $else {
		attr := os.stat(path)!
		return Modified{attr.mtime, 0}
	}
}

fn is_css(path string) bool {
	for extension in ['.css', '.scss', '.sass', '.less', '.styl', '.pcss'] {
		if path.ends_with(extension) {
			return true
		}
	}
	return false
}

fn append_unique(mut items []string, item string) {
	if item !in items {
		items << item
	}
}

fn script(src string, integrity string, nonce string) string {
	return '<script type="module" src="${escape(src)}"' + attributes(integrity, nonce) +
		'></script>'
}

fn stylesheet(href string, integrity string, nonce string) string {
	return '<link rel="stylesheet" href="${escape(href)}"' + attributes(integrity, nonce) + '>'
}

// attributes renders a tag's integrity and nonce attributes, leaving out
// the empty ones.
fn attributes(integrity string, nonce string) string {
	mut attrs := ''
	if integrity != '' {
		attrs += ' integrity="${escape(integrity)}"'
	}
	if nonce != '' {
		attrs += ' nonce="${escape(nonce)}"'
	}
	return attrs
}

// escape escapes text for HTML as Go's html.EscapeString does.
pub fn escape(s string) string {
	return s.replace_each(['&', '&amp;', "'", '&#39;', '<', '&lt;', '>', '&gt;', '"', '&#34;'])
}
