// Module storage reads, writes and serves files on local directories,
// S3-compatible buckets and read-through disks. It ports the Go port's
// storage package.
//
// The disks are in config.filesystems. The module's functions, such as put,
// get and url, use the application's default disk; use names another, and
// from returns the default disk itself:
//
//	storage.put(r, 'reports/monthly.csv', report)!
//	link := storage.use('public').url(r, 'avatars/1.png')!
//
// Paths are relative to the disk's root, with forward slashes. Reading a
// file that isn't there fails with a PathError that is_not_exist reports,
// and a path that isn't valid, such as one starting with a slash or with a
// .. segment, with one that is_invalid reports.
module storage

import context
import io
import json2
import os
import time
import laravel.aws
import laravel.config
import laravel.foundation
import laravel.log
import laravel.urls

// max_get is the most get and json read into memory: 8 MiB.
pub const max_get = 8 << 20

// temporary_prefix starts the names of files a local disk is still
// writing.
const temporary_prefix = '.laravel-storage-'

// ErrorKind is what a PathError is about.
pub enum ErrorKind {
	other
	not_exist
	invalid
}

// PathError is an operation on a path that failed, as Go's fs.PathError.
pub struct PathError {
	Error
pub:
	op     string
	path   string
	kind   ErrorKind
	reason string
}

pub fn (e PathError) msg() string {
	return '${e.op} ${e.path}: ${e.reason}'
}

fn not_exist(op string, path string) PathError {
	return PathError{
		op:     op
		path:   path
		kind:   .not_exist
		reason: 'file does not exist'
	}
}

fn invalid(op string, path string, reason string) PathError {
	return PathError{
		op:     op
		path:   path
		kind:   .invalid
		reason: 'invalid argument: ' + reason
	}
}

// is_not_exist tells whether err is a file that isn't there.
pub fn is_not_exist(err IError) bool {
	if err is PathError {
		return err.kind == .not_exist
	}
	return false
}

// is_invalid tells whether err is a path that isn't valid.
pub fn is_invalid(err IError) bool {
	if err is PathError {
		return err.kind == .invalid
	}
	return false
}

// TooLarge is a file over a read's limit.
pub struct TooLarge {
	Error
pub:
	detail string
}

pub fn (e TooLarge) msg() string {
	return 'storage: file is too large to read into memory: ' + e.detail
}

// Unsupported is an operation a disk can't do, such as a public URL for a
// private bucket.
pub struct Unsupported {
	Error
pub:
	detail string
}

pub fn (e Unsupported) msg() string {
	return e.detail + ': unsupported operation'
}

// unresolved is the error of a method without a context on a disk from
// use, which finds its disk only in a call's context.
const unresolved = 'storage: a disk from storage.use finds its disk in each call\'s context, so this method needs a disk from storage.from(ctx)'

// Metadata are a stored file's size, type and modification time.
pub struct Metadata {
pub:
	size i64
	// content_type comes from the file's extension or the storage
	// service, not its contents, so don't trust it to check an upload.
	// It's empty when neither gives one.
	content_type string
	// last_modified is the zero time when the disk doesn't say.
	last_modified time.Time
}

// Driver is where a disk keeps its files. Paths are clean by the time they
// arrive.
interface Driver {
mut:
	open_file(ctx context.Context, path string) !&File
	stat(ctx context.Context, path string) !Metadata
	write(ctx context.Context, path string, mut r io.Reader) !
	delete(ctx context.Context, path string) !
	list(ctx context.Context, directory string, recursive bool, directories bool) ![]string
	make_directory(ctx context.Context, path string) !
	directory_exists(ctx context.Context, path string) !bool
	delete_directory(ctx context.Context, path string) !
}

// Disks are an application's disks, which every Disk it returns shares.
@[heap]
pub struct Disks {
mut:
	named     map[string]Driver
	base_path string
	logger    &log.Logger = unsafe { nil }
	// app is the application's context, whose URLs and clock a disk uses
	// when it's called with a context that doesn't carry the application,
	// such as context.background() in a test.
	app ?context.Context
}

// Disk is a disk the application has: a local directory, an S3-compatible
// bucket, or a read-through disk. It may be used from several threads.
pub struct Disk {
	name string
	// resolved is false for a disk from use, which finds its disk in each
	// call's context.
	resolved bool
	// served is true for the application's disks, whose local files have
	// URLs.
	served bool
mut:
	driver Driver = Driver(&Unavailable{})
	disks  &Disks = unsafe { nil }
}

// open_disks opens every disk cfg describes and returns the default one,
// from which disk reaches the others, and the problems it finds. Relative
// local roots are under base_path, and logger takes the errors of
// read-through copies.
pub fn open_disks(cfg config.Filesystems, base_path string, logger &log.Logger) (Disk, []string) {
	mut set := &Disks{
		base_path: base_path
		logger:    if isnil(logger) { log.default_logger() } else { logger }
	}
	mut problems := []string{}
	mut names := cfg.disks.keys()
	names.sort()
	mut mounts := map[string]string{}
	for name in names {
		disk := cfg.disks[name] or { continue }
		if disk is config.LocalDisk {
			if disk.mount == '' {
				continue
			}
			check_mount(disk.mount) or { problems << 'storage: the ${name} disk: ${err.msg()}' }
			if other := mounts[disk.mount] {
				problems << 'storage: the ${other} and ${name} disks both mount ${disk.mount}: give one of them another mount'
			}
			mounts[disk.mount] = name
		}
	}
	for name in names {
		set.resolve(cfg.disks, name, []string{}) or { problems << 'storage: ${err.msg()}' }
	}
	if cfg.default !in cfg.disks {
		problems << 'storage: FILESYSTEM_DISK is set to ${quote(cfg.default)}, which isn\'t a disk in config.filesystems.disks'
	}
	driver := set.named[cfg.default] or { Driver(&Unavailable{}) }
	return Disk{
		name:     cfg.default
		resolved: true
		driver:   driver
		disks:    set
	}, problems
}

// new opens every disk cfg describes, as open_disks does, and fails with
// the problems it finds.
pub fn new(cfg config.Filesystems, base_path string, logger &log.Logger) !Disk {
	disk, problems := open_disks(cfg, base_path, logger)
	if problems.len > 0 {
		return error(problems.join('\n'))
	}
	return disk
}

// resolve opens the named disk, after the disks a read-through disk reads
// from.
fn (mut set Disks) resolve(cfg map[string]config.Disk, name string, visiting []string) !Driver {
	if opened := set.named[name] {
		return opened
	}
	if name in visiting {
		return error('a read-through cycle reaches the ${name} disk again')
	}
	disk := cfg[name] or { return error("there's no disk named ${name} in config.filesystems.disks") }
	mut path := visiting.clone()
	path << name
	opened := set.open_disk(disk, fn [mut set, cfg, path] (other string) !Driver {
		return set.resolve(cfg, other, path)
	}) or { return error('the ${name} disk: ${err.msg()}') }
	set.named[name] = opened
	return opened
}

fn (set &Disks) open_disk(disk config.Disk, named fn (name string) !Driver) !Driver {
	match disk {
		config.LocalDisk {
			if disk.root == '' {
				return error('a local disk needs a root')
			}
			root := if os.is_abs_path(disk.root) {
				disk.root
			} else {
				os.join_path(set.base_path, disk.root)
			}
			return Driver(&Local{
				root:   root
				mount:  disk.mount
				public: disk.public
			})
		}
		config.S3Disk {
			return new_s3(disk)
		}
		config.CloudDisk {
			return new_cloud(disk)
		}
		config.ReadThroughDisk {
			primary := named(disk.primary)!
			fallback := named(disk.fallback)!
			return Driver(&ReadThrough{
				primary:   primary
				fallback:  fallback
				promotion: disk.promotion
				logger:    set.logger
			})
		}
	}
}

// check_mount fails for a mount that isn't a plain path below the root.
fn check_mount(mount string) ! {
	segments := mount.split('/')
	bad := !mount.starts_with('/') || mount.ends_with('/') || mount.contains_any('?#%{}\\')
		|| segments[1..].any(it == '' || it == '.' || it == '..')
	if bad {
		return error("the mount ${quote(mount)} isn't a URL path below the root, such as /storage")
	}
}

// disk returns the disk called name. It panics when there's none.
pub fn (d Disk) disk(name string) Disk {
	if !d.resolved {
		return use(name)
	}
	opened := d.disks.named[name] or {
		panic("storage: there's no disk named ${name} in config.filesystems.disks")
	}
	return Disk{
		name:     name
		resolved: true
		served:   d.served
		driver:   opened
		disks:    d.disks
	}
}

// build makes a disk from a description without adding it to
// config.filesystems, such as for a directory a command is given. A
// read-through disk may name the application's disks. A built disk isn't
// served, so it has no URLs, and a local one can't have a mount.
pub fn (d Disk) build(disk config.Disk) !Disk {
	if !d.resolved {
		return error(unresolved)
	}
	if disk is config.LocalDisk {
		if disk.mount != '' {
			return error("storage: a built disk isn't served, so it can't have a mount")
		}
	}
	set := d.disks
	opened := set.open_disk(disk, fn [set] (name string) !Driver {
		return set.named[name] or { return error("there's no disk named ${name} in config.filesystems.disks") }
	}) or { return error('storage: ${err.msg()}') }
	return Disk{
		resolved: true
		driver:   opened
		disks:    d.disks
	}
}

// with_urls returns the disk with URLs for its local files, as the
// application's disks have.
pub fn (d Disk) with_urls() Disk {
	return Disk{
		...d
		served: true
	}
}

// in_application gives the disk and the others it reaches the application's
// context, for URLs asked for with a context that doesn't carry the
// application.
pub fn (d Disk) in_application(ctx context.Context) {
	if d.disks != unsafe { nil } {
		mut set := d.disks
		set.app = ctx
	}
}

// url_context is ctx when it carries the application, and otherwise the
// application's context, so a disk's URLs need no request.
fn (d Disk) url_context(ctx context.Context) context.Context {
	if _ := foundation.app_from(ctx) {
		return ctx
	}
	if d.disks != unsafe { nil } {
		if app := d.disks.app {
			return app
		}
	}
	return ctx
}

// read_stream opens the file at path to read as it's needed, whatever its
// size. Close it when done. A read-through disk copies a file it reads
// from its fallback to its primary, as its promotion says.
pub fn (d Disk) read_stream(ctx context.Context, path string) !&File {
	mut disk := d.in(ctx)
	clean_path := clean('open', path, false)!
	return disk.driver.open_file(ctx, clean_path)
}

// read_file returns the file at path, or its first limit+1 bytes when it's
// larger, so a caller with a limit can tell a file that passes it, as an
// email's attachments are read.
pub fn (d Disk) read_file(ctx context.Context, path string, limit i64) ![]u8 {
	mut file := d.read_stream(ctx, path)!
	defer {
		file.close()
	}
	return read_all_limited(mut file, limit + 1)
}

// write_stream writes everything r reads to path, making its directories
// and replacing what's there. A local disk writes to a temporary file and
// renames it into place once r ends, so readers never see half a file, and
// keeps the file to the application's user unless the disk is public. An
// S3 disk uploads a stream over 8 MiB in 8 MiB parts.
pub fn (d Disk) write_stream(ctx context.Context, path string, mut r io.Reader) ! {
	mut disk := d.in(ctx)
	clean_path := clean('write', path, false)!
	disk.driver.write(ctx, clean_path, mut r)!
}

// put writes contents to path, replacing what's there.
pub fn (d Disk) put(ctx context.Context, path string, contents []u8) ! {
	mut r := bytes_reader(contents)
	d.write_stream(ctx, path, mut r)!
}

// get reads the file at path, up to max_get bytes, and fails with TooLarge
// for a larger one: use get_with_limit or read_stream for those.
pub fn (d Disk) get(ctx context.Context, path string) ![]u8 {
	return d.get_with_limit(ctx, path, max_get)
}

// get_with_limit reads the file at path, up to limit bytes, and fails with
// TooLarge for a larger one, or one that grows past limit as it's read.
pub fn (d Disk) get_with_limit(ctx context.Context, path string, limit i64) ![]u8 {
	mut file := d.read_stream(ctx, path)!
	defer {
		file.close()
	}
	if file.size > limit {
		return TooLarge{
			detail: '${path} is ${file.size} bytes, over the limit of ${limit}'
		}
	}
	contents := read_all_limited(mut file, limit + 1)!
	if i64(contents.len) > limit {
		return TooLarge{
			detail: '${path} grew past the limit of ${limit} bytes'
		}
	}
	return contents
}

// json reads the file at path, up to max_get bytes, as T:
//
//	settings := disk.json[Settings](ctx, 'settings.json')!
pub fn (d Disk) json[T](ctx context.Context, path string) !T {
	contents := d.get(ctx, path)!
	return json2.decode[T](contents.bytestr())
}

// stat returns the size, type and modification time of the file at path.
pub fn (d Disk) stat(ctx context.Context, path string) !Metadata {
	mut disk := d.in(ctx)
	clean_path := clean('stat', path, false)!
	return disk.driver.stat(ctx, clean_path)
}

// exists tells whether a file is at path.
pub fn (d Disk) exists(ctx context.Context, path string) !bool {
	d.stat(ctx, path) or {
		if is_not_exist(err) {
			return false
		}
		return err
	}
	return true
}

// missing tells whether no file is at path.
pub fn (d Disk) missing(ctx context.Context, path string) !bool {
	return !d.exists(ctx, path)!
}

// size returns the size of the file at path.
pub fn (d Disk) size(ctx context.Context, path string) !i64 {
	return d.stat(ctx, path)!.size
}

// last_modified returns when the file at path last changed.
pub fn (d Disk) last_modified(ctx context.Context, path string) !time.Time {
	return d.stat(ctx, path)!.last_modified
}

// mime_type returns the type of the file at path, from its extension or
// the storage service, not its contents; empty when neither gives one.
pub fn (d Disk) mime_type(ctx context.Context, path string) !string {
	return d.stat(ctx, path)!.content_type
}

// delete removes the file at path; one that isn't there is fine. A
// read-through disk removes it from both its disks.
pub fn (d Disk) delete(ctx context.Context, path string) ! {
	mut disk := d.in(ctx)
	clean_path := clean('delete', path, false)!
	disk.driver.delete(ctx, clean_path)!
}

// files returns the files right in directory; '' is the disk's root.
pub fn (d Disk) files(ctx context.Context, directory string) ![]string {
	return d.list(ctx, directory, false, false)
}

// all_files returns the files in directory and its subdirectories.
pub fn (d Disk) all_files(ctx context.Context, directory string) ![]string {
	return d.list(ctx, directory, true, false)
}

// directories returns the directories right in directory.
pub fn (d Disk) directories(ctx context.Context, directory string) ![]string {
	return d.list(ctx, directory, false, true)
}

// all_directories returns the directories in directory, at any depth.
pub fn (d Disk) all_directories(ctx context.Context, directory string) ![]string {
	return d.list(ctx, directory, true, true)
}

fn (d Disk) list(ctx context.Context, directory string, recursive bool, directories bool) ![]string {
	mut disk := d.in(ctx)
	clean_dir := clean('list', directory, true)!
	return disk.driver.list(ctx, clean_dir, recursive, directories)
}

// make_directory makes the directory at path, and those it's in.
pub fn (d Disk) make_directory(ctx context.Context, path string) ! {
	mut disk := d.in(ctx)
	clean_path := clean('mkdir', path, false)!
	disk.driver.make_directory(ctx, clean_path)!
}

// directory_exists tells whether a directory is at path.
pub fn (d Disk) directory_exists(ctx context.Context, path string) !bool {
	mut disk := d.in(ctx)
	clean_path := clean('stat', path, false)!
	return disk.driver.directory_exists(ctx, clean_path)
}

// delete_directory removes the directory at path and everything in it; one
// that isn't there is fine.
pub fn (d Disk) delete_directory(ctx context.Context, path string) ! {
	mut disk := d.in(ctx)
	clean_path := clean('delete', path, false)!
	disk.driver.delete_directory(ctx, clean_path)!
}

// url returns the public URL of path. A public local disk's files are
// under its mount, an S3 disk's at config.S3Disk.url or the bucket, and a
// public Laravel Cloud bucket's at its url. A read-through disk takes the
// URL of the disk that has the file. A disk without public files, such as
// a private bucket or a local disk without a mount, fails with
// Unsupported.
pub fn (d Disk) url(ctx context.Context, path string) !string {
	mut disk := d.in(ctx)
	clean_path := clean('url', path, false)!
	mut store := store_of(ctx, mut disk.driver, clean_path)!
	if mut store is Local {
		if !store.public || !disk.serves(store) {
			return Unsupported{
				detail: 'storage: the ${disk.label()} disk has no public URLs'
			}
		}
		return urls.to(disk.url_context(ctx), store.mount + '/' + escape_path(clean_path))
	}
	if mut store is S3 {
		if store.private {
			return Unsupported{
				detail: 'storage: the ${disk.label()} disk is a private bucket, so its files have only temporary URLs'
			}
		}
		// S3 reads a + in a path as a space, so the key is escaped as the
		// requests the disk signs escape it.
		return store.public_url() + '/' + aws.escape(clean_path, true)
	}
	if mut store is Unavailable {
		return error(store.reason)
	}
	return Unsupported{
		detail: 'storage: the ${disk.label()} disk has no public URLs'
	}
}

// temporary_url returns a URL that downloads path until lifetime has
// passed. A local disk's is signed with APP_KEY and served at the disk's
// mount; an S3 disk's is presigned and goes to the bucket. A local disk
// without a mount fails with Unsupported.
pub fn (d Disk) temporary_url(ctx context.Context, path string, lifetime time.Duration) !string {
	mut disk := d.in(ctx)
	clean_path := clean('url', path, false)!
	mut store := store_of(ctx, mut disk.driver, clean_path)!
	request := disk.sign(ctx, mut store, clean_path, lifetime, false)!
	return request.url
}

// temporary_upload_url returns a request a browser sends to upload a file
// to path itself until lifetime has passed, such as a large video. Give
// the client its URL, method and headers as they are. A read-through disk
// takes uploads on its primary.
pub fn (d Disk) temporary_upload_url(ctx context.Context, path string, lifetime time.Duration) !SignedRequest {
	mut disk := d.in(ctx)
	clean_path := clean('url', path, false)!
	mut store := write_store(mut disk.driver)
	return disk.sign(ctx, mut store, clean_path, lifetime, true)
}

// SignedRequest is a presigned request a client sends to a disk itself,
// without the file passing through the application.
pub struct SignedRequest {
pub:
	url    string
	method string
	// header holds the headers to send as they are.
	header map[string]string
}

fn (d Disk) sign(ctx context.Context, mut store Driver, path string, lifetime time.Duration, upload bool) !SignedRequest {
	method, operation := if upload { 'PUT', 'upload' } else { 'GET', 'download' }
	if mut store is Local {
		if !d.serves(store) {
			return Unsupported{
				detail: "storage: the ${d.label()} disk has no mount, so it can't have temporary URLs"
			}
		}
		link := urls.temporary_signed_url(d.url_context(ctx), store.mount + '/' + escape_path(path), lifetime,
			{
			'operation': operation
		})!
		return SignedRequest{
			url:    link
			method: method
		}
	}
	if mut store is S3 {
		return store.presign(d.url_context(ctx), method, path, lifetime)
	}
	if mut store is Unavailable {
		return error(store.reason)
	}
	return Unsupported{
		detail: "storage: the ${d.label()} disk can't have temporary URLs"
	}
}

// serves tells whether the application serves a local disk's files at its
// mount, which only its named disks are.
fn (d Disk) serves(store &Local) bool {
	if store.mount == '' || !d.served || isnil(d.disks) {
		return false
	}
	for _, opened in d.disks.named {
		if opened is Local {
			if voidptr(opened) == voidptr(store) {
				return true
			}
		}
	}
	return false
}

fn (d Disk) label() string {
	return if d.name == '' { 'built' } else { d.name }
}

// Unavailable is a disk that can't work, which fails each operation with
// its reason.
@[heap]
struct Unavailable {
	reason string = 'storage: the disk is unavailable'
}

fn (mut u Unavailable) open_file(_ context.Context, _ string) !&File {
	return error(u.reason)
}

fn (mut u Unavailable) stat(_ context.Context, _ string) !Metadata {
	return error(u.reason)
}

fn (mut u Unavailable) write(_ context.Context, _ string, mut _ io.Reader) ! {
	return error(u.reason)
}

fn (mut u Unavailable) delete(_ context.Context, _ string) ! {
	return error(u.reason)
}

fn (mut u Unavailable) list(_ context.Context, _ string, _ bool, _ bool) ![]string {
	return error(u.reason)
}

fn (mut u Unavailable) make_directory(_ context.Context, _ string) ! {
	return error(u.reason)
}

fn (mut u Unavailable) directory_exists(_ context.Context, _ string) !bool {
	return error(u.reason)
}

fn (mut u Unavailable) delete_directory(_ context.Context, _ string) ! {
	return error(u.reason)
}

// store_of returns the local or S3 disk that has the file at path: on a
// read-through disk, the primary when it has the file, and the fallback
// otherwise.
fn store_of(ctx context.Context, mut d Driver, path string) !Driver {
	if mut d is ReadThrough {
		if _ := d.primary.stat(ctx, path) {
			return store_of(ctx, mut d.primary, path)
		} else {
			if !is_not_exist(err) {
				return err
			}
		}
		return store_of(ctx, mut d.fallback, path)
	}
	return d
}

// write_store returns the local or S3 disk that writes land on.
fn write_store(mut d Driver) Driver {
	if mut d is ReadThrough {
		return write_store(mut d.primary)
	}
	return d
}

// clean returns path without empty and . segments, or a PathError that
// is_invalid reports when it starts with a slash, climbs with .., or has
// a backslash or a control character. Only a directory may be empty, for
// the disk's root.
fn clean(op string, path string, directory bool) !string {
	if path.starts_with('/') || path.runes().any(it == `\\` || it < 0x20 || (it >= 0x7f && it < 0xa0)) {
		return invalid(op, path, 'storage paths are relative, with no backslashes or control characters')
	}
	mut segments := []string{}
	for segment in path.split('/') {
		if segment == '' || segment == '.' {
			continue
		}
		if segment == '..' {
			return invalid(op, path, "storage paths can't climb with ..")
		}
		if segment.starts_with(temporary_prefix) {
			return invalid(op, path, 'the ${temporary_prefix} prefix is kept for files that are still being written')
		}
		segments << segment
	}
	if segments.len == 0 && !directory {
		return invalid(op, path, 'the path names no file')
	}
	return segments.join('/')
}

// escape_path escapes each of a path's segments for a URL.
fn escape_path(path string) string {
	return path.split('/').map(path_escape(it)).join('/')
}

// path_escape escapes a path segment as Go's url.PathEscape does.
fn path_escape(s string) string {
	hex := '0123456789ABCDEF'
	mut out := []u8{}
	for b in s.bytes() {
		if (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`)
			|| b in [`-`, `_`, `.`, `~`, `$`, `&`, `+`, `,`, `:`, `;`, `=`, `@`] {
			out << b
		} else {
			out << `%`
			out << hex[b >> 4]
			out << hex[b & 15]
		}
	}
	return out.bytestr()
}

fn quote(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
}
