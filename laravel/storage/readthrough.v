module storage

import context
import io
import os
import laravel.config
import laravel.log

// ReadThrough reads from its primary, or from its fallback when the primary
// doesn't have the file. Writes and listings use the primary.
@[heap]
struct ReadThrough {
	promotion config.Promotion
mut:
	primary  Driver
	fallback Driver
	logger   &log.Logger = unsafe { nil }
}

// open reads a file the primary doesn't have from the fallback, and copies
// it to the primary as the promotion says. The copy goes through a
// temporary file, which the returned file reads.
fn (mut t ReadThrough) open_file(ctx context.Context, path string) !&File {
	if file := t.primary.open_file(ctx, path) {
		return file
	} else {
		if !is_not_exist(err) {
			return err
		}
	}
	mut file := t.fallback.open_file(ctx, path)!
	if t.promotion == .never {
		return file
	}
	defer {
		file.close()
	}
	spool_path := os.join_path(os.temp_dir(), 'laravel-storage-' + random_text())
	mut spool := os.open_file(spool_path, 'w+', 0o600)!
	mut content := &FileContent{
		file:   spool
		remove: spool_path
	}
	promoted := t.promote(ctx, path, mut file, mut content) or {
		content.close()
		return err
	}
	if p := promoted.file {
		content.close()
		return p
	}
	return &File{
		Metadata: file.Metadata
		path:     path
		content:  content
	}
}

// promote copies a file to the primary through a spool, and leaves the
// spool at its start to be read. It returns the primary's file instead
// when another request promoted the file meanwhile.
struct Promoted {
	file ?&File
}

fn (mut t ReadThrough) promote(ctx context.Context, path string, mut file File, mut spool FileContent) !Promoted {
	mut buf := []u8{len: 64 * 1024}
	for {
		n := read_some(mut file, mut buf)!
		if n < 0 {
			break
		}
		spool.file.write(buf[..n])!
	}
	if promoted := t.primary.open_file(ctx, path) {
		return Promoted{
			file: promoted
		}
	} else {
		if !is_not_exist(err) {
			return err
		}
	}
	spool.seek(0, 0)!
	t.primary.write(ctx, path, mut spool) or {
		if t.promotion == .required {
			return err
		}
		t.logger.error(ctx, "copying a file to a read-through disk's primary failed", log.attr('path',
			path), log.err('error', err))
	}
	spool.seek(0, 0)!
	return Promoted{}
}

fn (mut t ReadThrough) stat(ctx context.Context, path string) !Metadata {
	if metadata := t.primary.stat(ctx, path) {
		return metadata
	} else {
		if !is_not_exist(err) {
			return err
		}
	}
	return t.fallback.stat(ctx, path)
}

fn (mut t ReadThrough) write(ctx context.Context, path string, mut r io.Reader) ! {
	t.primary.write(ctx, path, mut r)!
}

// delete removes the file from both disks, so an old copy can't come back
// from the fallback.
fn (mut t ReadThrough) delete(ctx context.Context, path string) ! {
	t.fallback.delete(ctx, path)!
	t.primary.delete(ctx, path)!
}

fn (mut t ReadThrough) list(ctx context.Context, directory string, recursive bool, directories bool) ![]string {
	return t.primary.list(ctx, directory, recursive, directories)
}

fn (mut t ReadThrough) make_directory(ctx context.Context, path string) ! {
	t.primary.make_directory(ctx, path)!
}

fn (mut t ReadThrough) directory_exists(ctx context.Context, path string) !bool {
	if t.primary.directory_exists(ctx, path)! {
		return true
	}
	return t.fallback.directory_exists(ctx, path)
}

fn (mut t ReadThrough) delete_directory(ctx context.Context, path string) ! {
	t.fallback.delete_directory(ctx, path)!
	t.primary.delete_directory(ctx, path)!
}
