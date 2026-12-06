module laraveltest

import context
import os
import rand
import laravel
import laravel.config
import laravel.storage

// FakedDisks is what fake_disks did while the application was configured:
// the directories it made, and a disk it couldn't find.
@[heap]
struct FakedDisks {
mut:
	dirs    []string
	missing string
}

// fake_disks replaces each named disk with a local one in a new temporary
// directory, which closing the client removes, so tests never read or change
// real local or S3 storage. An empty list fakes the default disk, the one
// FILESYSTEM_DISK names. Faked local disks keep their mount and visibility.
// Faked S3 disks become public and serve files at /<name>. Faked Laravel
// Cloud buckets also mount at /<name>, a private one serving files only
// through temporary URLs. It runs after Options.configure, so it fakes the
// disks configure adds; a name that isn't a disk then fails the test.
fn fake_disks(opts laravel.Options, names []string, faked &FakedDisks) laravel.Options {
	configure := opts.configure
	return laravel.Options{
		...opts
		configure: fn [configure, names, faked] (mut cfg config.Config, mut env config.Env) {
			mut record := unsafe { faked }
			if configure != unsafe { nil } {
				configure(mut cfg, mut env)
			}
			mut disks := cfg.filesystems.disks.clone()
			wanted := if names.len == 0 { [cfg.filesystems.default] } else { names }
			for name in wanted {
				disk := disks[name] or {
					if record.missing == '' {
						record.missing = name
					}
					continue
				}
				dir := os.join_path(os.temp_dir(), 'laraveltest-disk-${rand.ulid()}')
				os.mkdir_all(dir) or {}
				record.dirs << dir
				mut fake := config.LocalDisk{
					root: dir
				}
				match disk {
					config.LocalDisk {
						fake = config.LocalDisk{
							...fake
							mount:  disk.mount
							public: disk.public
						}
					}
					config.S3Disk {
						fake = config.LocalDisk{
							...fake
							mount:  '/' + name
							public: true
						}
					}
					config.CloudDisk {
						fake = config.LocalDisk{
							...fake
							mount:  '/' + name
							public: disk.url != ''
						}
					}
					else {}
				}
				disks[name] = fake
			}
			cfg.filesystems.disks = disks
		}
	}
}

// remove_faked_disks removes the directories fake_disks made.
fn remove_faked_disks(dirs []string) {
	for dir in dirs {
		os.rmdir_all(dir) or {}
	}
}

// disk returns the application's disk named name, with test assertions:
//
//	client.disk('public').assert_exists('avatars/1.png')
pub fn (c &Client) disk(name string) &Disk {
	return &Disk{
		Disk: storage.from(c.context()).disk(name)
	}
}

// Disk is a storage disk with test assertions, from Client.disk. Each
// assertion fails the test, and returns the disk for chaining.
pub struct Disk {
	storage.Disk
}

// assert_exists fails the test unless a file exists at path on the disk.
pub fn (d &Disk) assert_exists(path string) &Disk {
	exists := d.exists(context.background(), path) or {
		panic('expected the file ${path} to exist on the disk, but it doesn\'t: ${err.msg()}')
		return d
	}
	if !exists {
		panic('expected the file ${path} to exist on the disk, but it doesn\'t')
	}
	return d
}

// assert_missing fails the test if a file exists at path on the disk.
pub fn (d &Disk) assert_missing(path string) &Disk {
	exists := d.exists(context.background(), path) or {
		panic('expected no file at ${path} on the disk, but there is one: ${err.msg()}')
		return d
	}
	if exists {
		panic('expected no file at ${path} on the disk, but there is one')
	}
	return d
}

// assert_contents fails the test unless the file at path can be read and
// holds want.
pub fn (d &Disk) assert_contents(path string, want string) &Disk {
	got := d.get(context.background(), path) or {
		panic('expected the file ${path} to hold ${disk_quote(want)}, but it can\'t be read: ${err.msg()}')
		return d
	}
	if got.bytestr() != want {
		panic('expected the file ${path} to hold ${disk_quote(want)}, but it holds ${disk_quote(got.bytestr())}')
	}
	return d
}

fn disk_quote(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for c in s.bytes() {
		match c {
			`"`, `\\` {
				out << `\\`
				out << c
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			else {
				out << c
			}
		}
	}
	out << `"`
	return out.bytestr()
}
