module laravel

import laravel.config
import laravel.routing
import laravel.storage
import laravel.urls
import laravel.web
import net.urllib

// mount_disks serves each local disk with a mount at its mount, after the
// routes, so a route at the same path wins. Each is a fallback named
// storage.<disk>, such as storage.public.
fn mount_disks(mut router routing.Router, cfg config.Filesystems) {
	mut names := cfg.disks.keys()
	names.sort()
	for name in names {
		disk := cfg.disks[name] or { continue }
		if disk is config.LocalDisk {
			if disk.mount == '' {
				continue
			}
			mounted := MountedDisk{
				name:   name
				public: disk.public
			}
			mut group := router.prefix(disk.mount)
			group.fallback(fn [mounted] (mut r web.Request) web.Response {
				return mounted.serve(mut r)
			}).raw_body().name('storage.' + name)
		}
	}
}

// MountedDisk is a local disk the application serves.
struct MountedDisk {
	name   string
	public bool
}

// serve answers requests for the disk's files. A public disk's files
// download without a signature. Every other request needs a temporary URL
// for its operation: a download, or an upload that PUTs the file.
fn (m MountedDisk) serve(mut r web.Request) web.Response {
	upload := r.method == 'PUT'
	if r.method != 'GET' && r.method != 'HEAD' && !upload {
		return web.fail(web.HttpError{
			status:  405
			headers: {
				'Allow': 'GET, HEAD, PUT'
			}
		})
	}
	query := r.raw_query.split('&').filter(it != '').map(query_pair(it))
	operations := query.filter(it[0] == 'operation').map(it[1])
	if !m.public || upload || operations.len > 0 {
		operation := if upload { 'upload' } else { 'download' }
		expiries := query.filter(it[0] == 'expires')
		// No ignored parameter may change what a signature allows.
		if operations != [operation] || expiries.len != 1 {
			return web.abort(404)
		}
		urls.verify_strict(r.ctx, r.raw_path, r.raw_query) or { return web.abort(404) }
	}
	disk := storage.from(r.ctx).disk(m.name)
	path := r.path_value('fallback')
	if !upload {
		mut res := web.disk_file(disk, path)
		if !m.public {
			res = res.with_header('Cache-Control', 'private, no-store')
		}
		return res
	}
	// The body goes to the disk whatever its type, so it's held to the
	// limit on uploads rather than on bodies.
	r.check_upload_limit() or { return web.fail(err) }
	mut reader := storage.bytes_reader(r.body.bytes())
	disk.write_stream(r.ctx, path, mut reader) or {
		if storage.is_invalid(err) {
			return web.abort(404)
		}
		return web.fail(err)
	}
	return web.no_content()
}

// query_pair decodes a query string's name=value pair, as Go's url.Query
// does.
fn query_pair(pair string) []string {
	name := pair.all_before('=')
	value := if pair.contains('=') { pair.all_after('=') } else { '' }
	return [urllib.query_unescape(name) or { name }, urllib.query_unescape(value) or { value }]
}
