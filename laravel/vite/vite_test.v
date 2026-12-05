// The Go port's vite/vite_test.go.
module vite

import context
import os
import rand

fn temp_dir() string {
	dir := os.join_path(os.temp_dir(), 'vite_${os.getpid()}_${rand.u64()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

// build writes a manifest with one entry and the given modification time.
fn build(dir string, file string, modified i64) {
	path := os.join_path(dir, 'build', '.vite', 'manifest.json')
	write(path, '{"resources/js/app.tsx": {"file": "assets/${file}"}}')
	os.utime(path, int(modified), int(modified)) or { panic(err) }
}

fn write(path string, contents string) {
	os.mkdir_all(os.dir(path)) or { panic(err) }
	os.write_file(path, contents) or { panic(err) }
}

fn tags_of(mut v Vite, entries ...string) string {
	list := if entries.len == 0 { ['resources/js/app.tsx'] } else { entries }
	return v.tags(context.background(), ...list) or { panic(err) }
}

fn test_a_manifest_is_read_again_when_it_changes() {
	dir := temp_dir()
	build(dir, 'app-1.js', 1)
	mut v := new(dir)
	first := v.manifest_hash() or { '' }
	build(dir, 'app-2.js', 2)
	got := tags_of(mut v)
	assert got.contains('assets/app-2.js'), 'tags after a rebuild are ${got}'
	second := v.manifest_hash() or { '' }
	assert second != first, 'the hash stayed ${first} after a rebuild'
}

fn test_a_cached_manifest_is_read_once() {
	dir := temp_dir()
	build(dir, 'app-1.js', 1)
	mut v := new(dir)
	v.cache = true
	first := v.manifest_hash() or { '' }
	build(dir, 'app-2.js', 2)
	got := tags_of(mut v)
	assert got.contains('assets/app-1.js'), 'tags after a rebuild are ${got}'
	second := v.manifest_hash() or { '' }
	assert second == first, 'the hash changed to ${second}'
}

fn test_the_manifest_is_found_where_the_laravel_plugin_writes_it() {
	dir := temp_dir()
	write(os.join_path(dir, 'build', 'manifest.json'), '{"resources/js/app.tsx": {"file": "assets/app-plugin.js"}}')
	mut v := new(dir)
	got := tags_of(mut v)
	assert got.contains('assets/app-plugin.js'), 'tags are ${got}'
}

fn test_imported_stylesheets_come_before_the_entrys_own() {
	dir := temp_dir()
	write(os.join_path(dir, 'build', '.vite', 'manifest.json'), '{
		"resources/js/app.tsx": {"file": "assets/app.js", "css": ["assets/app.css"], "imports": ["_vendor.js"]},
		"_vendor.js": {"file": "assets/vendor.js", "css": ["assets/vendor.css"], "imports": ["_shared.js"]},
		"_shared.js": {"file": "assets/shared.js", "css": ["assets/shared.css"], "imports": ["_vendor.js"]}
	}')
	want := [
		'<link rel="stylesheet" href="/build/assets/shared.css">',
		'<link rel="stylesheet" href="/build/assets/vendor.css">',
		'<link rel="stylesheet" href="/build/assets/app.css">',
		'<link rel="modulepreload" href="/build/assets/vendor.js">',
		'<link rel="modulepreload" href="/build/assets/shared.js">',
		'<script type="module" src="/build/assets/app.js"></script>',
	].join('\n')
	mut v := new(dir)
	assert tags_of(mut v) == want
}

fn test_the_build_directory() {
	dir := temp_dir()
	build(dir, 'app.js', 1)
	mut v := new(dir)
	v.build_dir = '/build/'
	assert tags_of(mut v) == '<script type="module" src="/build/assets/app.js"></script>'

	root := temp_dir()
	write(os.join_path(root, '.vite', 'manifest.json'), '{"resources/js/app.tsx": {"file": "assets/app.js"}}')
	mut in_public := new(root)
	in_public.build_dir = ''
	assert tags_of(mut in_public) == '<script type="module" src="/assets/app.js"></script>'
}

fn test_the_development_server() {
	dir := temp_dir()
	write(os.join_path(dir, 'hot'), 'http://localhost:5173/\n')
	mut v := new(dir)
	want := [
		'<script type="module" src="http://localhost:5173/@vite/client"></script>',
		'<link rel="stylesheet" href="http://localhost:5173/resources/css/app.css">',
		'<script type="module" src="http://localhost:5173/resources/js/app.tsx"></script>',
	].join('\n')
	assert tags_of(mut v, 'resources/css/app.css', 'resources/js/app.tsx') == want
	refresh := v.react_refresh(context.background())
	assert refresh.contains("import RefreshRuntime from 'http://localhost:5173/@react-refresh'"), refresh
	assert refresh.contains('window.$RefreshReg$ = () => {}'), refresh

	os.rm(os.join_path(dir, 'hot')) or {}
	assert v.react_refresh(context.background()) == ''
}

fn test_tag_attributes_are_escaped() {
	dir := temp_dir()
	write(os.join_path(dir, 'hot'), 'http://localhost:5173')
	mut v := new(dir)
	got := tags_of(mut v, 'x"></script><script>alert(1)</script>')
	assert !got.contains('<script>alert') && got.contains('x&#34;&gt;&lt;/script&gt;'), got
}

fn test_tags_carry_the_requests_nonce() {
	dir := temp_dir()
	write(os.join_path(dir, 'build', 'manifest.json'), '{
		"resources/js/app.tsx": {"file": "assets/app.js", "css": ["assets/app.css"], "imports": ["_shared.js"]},
		"_shared.js": {"file": "assets/shared.js"}
	}')
	ctx := with_csp_nonce(context.background(), 'r4nd0m')
	mut built := new(dir)
	got := built.tags(ctx, 'resources/js/app.tsx')!
	want := [
		'<link rel="stylesheet" href="/build/assets/app.css" nonce="r4nd0m">',
		'<link rel="modulepreload" href="/build/assets/shared.js" nonce="r4nd0m">',
		'<script type="module" src="/build/assets/app.js" nonce="r4nd0m"></script>',
	].join('\n')
	assert got == want

	write(os.join_path(dir, 'hot'), 'http://localhost:5173')
	mut v := new(dir)
	dev := v.tags(ctx, 'resources/css/app.css')!
	assert dev.count(' nonce="r4nd0m"') == 2, dev
	assert v.react_refresh(ctx).starts_with('<script type="module" nonce="r4nd0m">')
}

fn test_tags_carry_the_manifests_integrity_hashes() {
	dir := temp_dir()
	write(os.join_path(dir, 'build', 'manifest.json'), '{
		"resources/js/app.tsx": {"file": "assets/app.js", "css": ["assets/app.css"], "imports": ["_shared.js"], "integrity": "sha384-app"},
		"_shared.js": {"file": "assets/shared.js", "integrity": "sha384-shared"},
		"resources/css/app.css": {"file": "assets/app.css", "integrity": "sha384-css"},
		"resources/js/admin.tsx": {"file": "assets/admin.js", "css": ["assets/admin.css"]}
	}')
	want := [
		'<link rel="stylesheet" href="/build/assets/app.css" integrity="sha384-css">',
		'<link rel="stylesheet" href="/build/assets/admin.css">',
		'<link rel="modulepreload" href="/build/assets/shared.js" integrity="sha384-shared">',
		'<script type="module" src="/build/assets/app.js" integrity="sha384-app"></script>',
		'<script type="module" src="/build/assets/admin.js"></script>',
	].join('\n')
	mut v := new(dir)
	assert tags_of(mut v, 'resources/js/app.tsx', 'resources/js/admin.tsx') == want
}

fn test_missing_builds_and_entries_are_errors() {
	mut empty := new(temp_dir())
	empty.tags(context.background(), 'resources/js/app.tsx') or {
		assert is_no_manifest(err), err.msg()
	}
	if _ := empty.tags(context.background(), 'resources/js/app.tsx') {
		assert false, 'tags without a build'
	}

	dir := temp_dir()
	build(dir, 'app.js', 1)
	mut v := new(dir)
	if _ := v.tags(context.background(), 'resources/js/missing.tsx') {
		assert false, 'tags for a missing entry'
	} else {
		assert err.msg().contains('resources/js/missing.tsx'), err.msg()
	}
}

fn test_an_asset_is_the_builds_copy_or_the_development_servers() {
	dir := temp_dir()
	write(os.join_path(dir, 'build', 'manifest.json'), '{"resources/images/logo.png": {"file": "assets/logo-4f2a9c1b.png"}}')
	mut v := new(dir)
	assert v.asset('resources/images/logo.png')! == '/build/assets/logo-4f2a9c1b.png'
	if _ := v.asset('resources/images/missing.png') {
		assert false, 'an asset that is not in the build'
	} else {
		assert err.msg().contains('resources/images/missing.png'), err.msg()
	}
	write(os.join_path(dir, 'hot'), 'http://localhost:5173\n')
	assert v.asset('resources/images/logo.png')! == 'http://localhost:5173/resources/images/logo.png'
}

// The manifest hash is Go's FNV-64a of the file, in 16 hex digits.
fn test_the_manifest_hash_is_fnv_64a() {
	dir := temp_dir()
	write(os.join_path(dir, 'build', 'manifest.json'), '{}')
	mut v := new(dir)
	// FNV-64a of "{}", as Go's hash/fnv computes it.
	assert v.manifest_hash()! == '${fnv_of('{}'):016x}'
	assert v.manifest_hash()!.len == 16
}

fn fnv_of(s string) u64 {
	mut h := u64(0xcbf29ce484222325)
	for b in s.bytes() {
		h ^= u64(b)
		h *= 0x100000001b3
	}
	return h
}
