module storage

import context

// copy copies the file at path to destination on the disk, replacing
// what's there. A path and destination that are one file fail with a
// PathError that is_invalid reports.
pub fn (d Disk) copy(ctx context.Context, path string, destination string) ! {
	mut disk := d.in(ctx)
	transfer(ctx, mut disk.driver, path, mut disk.driver, destination, false)!
}

// move moves the file at path to destination on the disk, replacing
// what's there. A local disk renames it.
pub fn (d Disk) move(ctx context.Context, path string, destination string) ! {
	mut disk := d.in(ctx)
	transfer(ctx, mut disk.driver, path, mut disk.driver, destination, true)!
}

// copy_to_disk copies the file at path to another disk, at as or, when
// as is empty, at path. Between two S3 disks of one service and region,
// files up to 5 GiB are copied inside S3:
//
//	local.copy_to_disk(ctx, 'reports/annual.pdf', s3, '')!
pub fn (d Disk) copy_to_disk(ctx context.Context, path string, to Disk, stored_as string) ! {
	mut disk := d.in(ctx)
	mut target := to.in(ctx)
	transfer(ctx, mut disk.driver, path, mut target.driver, if stored_as != '' { stored_as } else { path },
		false)!
}

// move_to_disk moves the file at path to another disk, at as or path. It
// copies the file first, and deletes the original once the copy worked.
pub fn (d Disk) move_to_disk(ctx context.Context, path string, to Disk, stored_as string) ! {
	mut disk := d.in(ctx)
	mut target := to.in(ctx)
	transfer(ctx, mut disk.driver, path, mut target.driver, if stored_as != '' { stored_as } else { path },
		true)!
}

// transfer copies path on source to destination on target, inside S3 or
// by renaming when it can, and by streaming the file otherwise. A move
// then deletes the original. A read-through source reads the file from
// whichever disk has it, without promoting it, and a move deletes it from
// both.
fn transfer(ctx context.Context, mut source Driver, path_in string, mut target Driver, destination_in string, move bool) ! {
	path := clean('copy', path_in, false)!
	destination := clean('copy', destination_in, false)!
	mut from := store_of(ctx, mut source, path)!
	mut to := write_store(mut target)
	checked := if move { leaves(mut source) } else { [from] }
	for store in checked {
		if same_object(store, path, to, destination) {
			return PathError{
				op:     'copy'
				path:   destination
				kind:   .invalid
				reason: "invalid argument: a file can't be copied or moved onto itself"
			}
		}
	}
	done := fast_transfer(ctx, mut from, path, mut to, destination, move)!
	if !done {
		mut file := from.open_file(ctx, path)!
		to.write(ctx, destination, mut file) or {
			file.close()
			return err
		}
		file.close()
	}
	if move {
		source.delete(ctx, path)!
	}
}

// fast_transfer copies inside S3 or renames on one local disk, and tells
// whether it could.
fn fast_transfer(ctx context.Context, mut from Driver, path string, mut to Driver, destination string, move bool) !bool {
	if mut from is S3 {
		if mut to is S3 {
			return to.copy_from(ctx, mut from, path, destination)
		}
	}
	if mut from is Local {
		if mut to is Local {
			if move && from.same_root(to) {
				from.rename(path, destination)!
				return true
			}
		}
	}
	return false
}

// leaves returns the local and S3 disks a disk keeps files on.
fn leaves(mut d Driver) []Driver {
	if mut d is ReadThrough {
		mut out := leaves(mut d.primary)
		out << leaves(mut d.fallback)
		return out
	}
	return [d]
}

// same_object tells whether path on a and destination on b are one file.
fn same_object(a Driver, path string, b Driver, destination string) bool {
	if a is Local {
		if b is Local {
			return (path == destination && a.same_root(b)) || a.same_file(path, b, destination)
		}
	}
	if a is S3 {
		if b is S3 {
			return path == destination && a.endpoint == b.endpoint && a.bucket == b.bucket
		}
	}
	return false
}
