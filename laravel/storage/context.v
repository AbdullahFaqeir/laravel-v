module storage

import context
import io
import time
import laravel.config

const disks_key = 'laravel.storage'

// with_disk returns ctx carrying an application's default disk, which the
// module's functions use.
pub fn with_disk(ctx context.Context, disk Disk) context.Context {
	boxed := &Disk{
		...disk
	}
	return context.with_value(ctx, disks_key, context.Any(boxed))
}

// from returns the default disk of the application ctx carries, set by
// FILESYSTEM_DISK; disk reaches the others:
//
//	link := storage.from(r).disk('public').url(r, 'avatars/1.png')!
//
// It panics when ctx carries no application.
pub fn from(ctx context.Context) Disk {
	return from_named(ctx, 'storage.from')
}

fn from_named(ctx context.Context, function string) Disk {
	if value := ctx.value(disks_key) {
		if value is &Disk {
			return *value
		}
	}
	panic(function +
		" needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
}

// use returns a disk that finds the disk called name in the context each
// call is given, so ctx is passed once:
//
//	storage.use('s3').put(r, 'reports/monthly.csv', report)!
//
// Methods without a context, such as build, need a disk from from.
pub fn use(name string) Disk {
	return Disk{
		name: name
	}
}

// in returns d, or for a disk from use, the disk it names in the
// application ctx carries.
fn (d Disk) in(ctx context.Context) Disk {
	if d.resolved {
		return d
	}
	return from_named(ctx, 'storage.use').disk(d.name)
}

// write_stream writes what r reads to path on the default disk, as
// Disk.write_stream does.
pub fn write_stream(ctx context.Context, path string, mut r io.Reader) ! {
	from_named(ctx, 'storage.write_stream').write_stream(ctx, path, mut r)!
}

// json reads the file at path on the default disk as T:
//
//	settings := storage.json[Settings](r, 'settings.json')!
pub fn json[T](ctx context.Context, path string) !T {
	return from_named(ctx, 'storage.json').json[T](ctx, path)
}

// build makes a disk that isn't in the configuration, as Disk.build does.
pub fn build(ctx context.Context, disk config.Disk) !Disk {
	return from_named(ctx, 'storage.build').build(disk)
}

// put writes contents to path on the default disk, as Disk.put does.
pub fn put(ctx context.Context, path string, contents []u8) ! {
	from_named(ctx, 'storage.put').put(ctx, path, contents)!
}

// get reads the file at path on the default disk, as Disk.get does.
pub fn get(ctx context.Context, path string) ![]u8 {
	return from_named(ctx, 'storage.get').get(ctx, path)
}

// get_with_limit reads up to limit bytes of the file at path on the default disk.
pub fn get_with_limit(ctx context.Context, path string, limit i64) ![]u8 {
	return from_named(ctx, 'storage.get_with_limit').get_with_limit(ctx, path, limit)
}

// read_stream opens path on the default disk, as Disk.read_stream does.
pub fn read_stream(ctx context.Context, path string) !&File {
	return from_named(ctx, 'storage.read_stream').read_stream(ctx, path)
}

// exists tells whether a file is at path on the default disk.
pub fn exists(ctx context.Context, path string) !bool {
	return from_named(ctx, 'storage.exists').exists(ctx, path)
}

// missing tells whether no file is at path on the default disk.
pub fn missing(ctx context.Context, path string) !bool {
	return from_named(ctx, 'storage.missing').missing(ctx, path)
}

// delete removes path from the default disk.
pub fn delete(ctx context.Context, path string) ! {
	from_named(ctx, 'storage.delete').delete(ctx, path)!
}

// copy copies path to destination on the default disk.
pub fn copy(ctx context.Context, path string, destination string) ! {
	from_named(ctx, 'storage.copy').copy(ctx, path, destination)!
}

// move moves path to destination on the default disk.
pub fn move(ctx context.Context, path string, destination string) ! {
	from_named(ctx, 'storage.move').move(ctx, path, destination)!
}

// copy_to_disk copies path from the default disk to another.
pub fn copy_to_disk(ctx context.Context, path string, to Disk, stored_as string) ! {
	from_named(ctx, 'storage.copy_to_disk').copy_to_disk(ctx, path, to, stored_as)!
}

// move_to_disk moves path from the default disk to another.
pub fn move_to_disk(ctx context.Context, path string, to Disk, stored_as string) ! {
	from_named(ctx, 'storage.move_to_disk').move_to_disk(ctx, path, to, stored_as)!
}

// size returns the size of path on the default disk.
pub fn size(ctx context.Context, path string) !i64 {
	return from_named(ctx, 'storage.size').size(ctx, path)
}

// last_modified returns when path on the default disk last changed.
pub fn last_modified(ctx context.Context, path string) !time.Time {
	return from_named(ctx, 'storage.last_modified').last_modified(ctx, path)
}

// mime_type returns the type of path on the default disk.
pub fn mime_type(ctx context.Context, path string) !string {
	return from_named(ctx, 'storage.mime_type').mime_type(ctx, path)
}

// stat returns the metadata of path on the default disk.
pub fn stat(ctx context.Context, path string) !Metadata {
	return from_named(ctx, 'storage.stat').stat(ctx, path)
}

// files lists the files right in directory on the default disk.
pub fn files(ctx context.Context, directory string) ![]string {
	return from_named(ctx, 'storage.files').files(ctx, directory)
}

// all_files lists the files in directory on the default disk, at any depth.
pub fn all_files(ctx context.Context, directory string) ![]string {
	return from_named(ctx, 'storage.all_files').all_files(ctx, directory)
}

// directories lists the directories right in directory on the default disk.
pub fn directories(ctx context.Context, directory string) ![]string {
	return from_named(ctx, 'storage.directories').directories(ctx, directory)
}

// all_directories lists the directories in directory on the default disk, at any depth.
pub fn all_directories(ctx context.Context, directory string) ![]string {
	return from_named(ctx, 'storage.all_directories').all_directories(ctx, directory)
}

// make_directory makes the directory path on the default disk.
pub fn make_directory(ctx context.Context, path string) ! {
	from_named(ctx, 'storage.make_directory').make_directory(ctx, path)!
}

// directory_exists tells whether a directory is at path on the default disk.
pub fn directory_exists(ctx context.Context, path string) !bool {
	return from_named(ctx, 'storage.directory_exists').directory_exists(ctx, path)
}

// delete_directory removes the directory path on the default disk.
pub fn delete_directory(ctx context.Context, path string) ! {
	from_named(ctx, 'storage.delete_directory').delete_directory(ctx, path)!
}

// url returns the public URL of path on the default disk.
pub fn url(ctx context.Context, path string) !string {
	return from_named(ctx, 'storage.url').url(ctx, path)
}

// temporary_url returns a URL that downloads path on the default disk until lifetime has passed.
pub fn temporary_url(ctx context.Context, path string, lifetime time.Duration) !string {
	return from_named(ctx, 'storage.temporary_url').temporary_url(ctx, path, lifetime)
}

// temporary_upload_url returns a request that uploads path to the default disk until lifetime has passed.
pub fn temporary_upload_url(ctx context.Context, path string, lifetime time.Duration) !SignedRequest {
	return from_named(ctx, 'storage.temporary_upload_url').temporary_upload_url(ctx, path, lifetime)
}
