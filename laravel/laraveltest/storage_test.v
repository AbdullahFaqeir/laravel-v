// Storage in an application: disks served at their mounts, uploads stored
// on disks, temporary URLs and faked disks, as the Go port's
// storage_test.go checks them.
module laraveltest

import context
import os
import rand
import time
import laravel
import laravel.config
import laravel.queue
import laravel.queuetest
import laravel.routing
import laravel.storage
import laravel.web

struct AvatarForm {
	avatar ?&web.Upload
}

fn storage_api(mut route routing.Router, _ &config.Config) {
	route.post('/avatar', fn (mut r web.Request) web.Response {
		form := r.bind[AvatarForm]() or { return web.fail(err) }
		avatar := form.avatar or { return web.abort(422) }
		path := avatar.store(r.ctx, storage.use('public'), 'avatars') or { return web.fail(err) }
		return web.text(path)
	})
	route.post('/avatar/{user}', fn (mut r web.Request) web.Response {
		form := r.bind[AvatarForm]() or { return web.fail(err) }
		avatar := form.avatar or { return web.abort(422) }
		path := avatar.store_as(r.ctx, storage.from(r.ctx).disk('public'), 'avatars/',
			r.path_value('user') + '.' + avatar.extension()) or { return web.fail(err) }
		return web.text(path)
	})
	route.get('/invoice', fn (mut r web.Request) web.Response {
		return web.disk_download(storage.from(r.ctx), 'invoices/1.pdf', 'Invoice.pdf')
	})
	route.get('/invoice/temporary', fn (mut r web.Request) web.Response {
		link := storage.temporary_url(r.ctx, 'invoices/1.pdf', time.minute) or {
			return web.fail(err)
		}
		return web.text(link)
	})
	route.get('/upload-url', fn (mut r web.Request) web.Response {
		upload := storage.temporary_upload_url(r.ctx, 'incoming/video.mp4', time.minute) or {
			return web.fail(err)
		}
		return web.text(upload.method + ' ' + upload.url)
	})
}

fn storage_web(mut route routing.Router, _ &config.Config) {
	route.get('/storage/taken', fn (mut r web.Request) web.Response {
		return web.text('the route')
	})
}

fn storage_options(configure fn (mut cfg config.Config, mut env config.Env)) laravel.Options {
	return laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: configure
		routes:    laravel.Routes{
			api: storage_api
			web: storage_web
		}
	}
}

fn storage_app() &Client {
	return new(storage_options(unsafe { nil }), fake_disks: ['local', 'public'])
}

const png = '\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89'

fn test_uploads_are_stored_on_disks() {
	client := storage_app()

	stored := client.upload('/api/avatar', {}, UploadFile{'avatar', 'me.gif', png}).assert_ok().body()
	assert stored.starts_with('avatars/') && stored.ends_with('.png')
		&& stored.len == 'avatars/'.len + 40 + '.png'.len, 'store returned ${stored}, want avatars/ and 40 random characters with the extension of the file\'s bytes'
	client.disk('public').assert_contents(stored, png)

	client.upload('/api/avatar/7', {}, UploadFile{'avatar', 'me.png', png}).assert_ok().assert_see('avatars/7.png')
	client.disk('public').assert_exists('avatars/7.png')
	client.disk('local').assert_missing('avatars/7.png')

	link := client.disk('public').url(context.background(), 'avatars/7.png') or { panic(err) }
	assert link == 'http://localhost/storage/avatars/7.png'
	client.get('/storage/avatars/7.png').assert_ok().assert_header('Content-Type', 'image/png').assert_header('X-Content-Type-Options',
		'nosniff').assert_header_missing('Cache-Control')
}

fn test_private_files_need_a_temporary_url() {
	client := storage_app()
	client.disk('local').put(context.background(), 'invoices/1.pdf', '%PDF-1.7'.bytes()) or {
		panic(err)
	}

	client.get('/storage/private/local/invoices/1.pdf').assert_not_found()

	link := client.get('/api/invoice/temporary').assert_ok().body()
	assert link.starts_with('http://localhost/storage/private/local/invoices/1.pdf?expires='), link
	client.get(link).assert_ok().assert_see('%PDF-1.7').assert_header('Cache-Control', 'private, no-store')
	client.head(link).assert_ok()

	client.get(link.replace_once('1.pdf', '2.pdf')).assert_not_found()
	client.get(link.replace_once('operation=download', 'operation=upload')).assert_not_found()
	client.request('PUT', link, body: 'replaced').assert_not_found()
	client.disk('local').assert_contents('invoices/1.pdf', '%PDF-1.7')

	client.disk('local').put(context.background(), 'invoices/March 2026, final.pdf', '%PDF-1.7 March'.bytes()) or {
		panic(err)
	}
	march := client.disk('local').temporary_url(context.background(), 'invoices/March 2026, final.pdf',
		time.minute) or { panic(err) }
	client.get(march).assert_ok().assert_see('%PDF-1.7 March')
}

fn test_temporary_urls_expire() {
	client := storage_app()
	link := client.disk('local').temporary_url(client.context(), 'invoices/1.pdf', -time.second) or {
		panic(err)
	}
	client.disk('local').put(context.background(), 'invoices/1.pdf', '%PDF'.bytes()) or { panic(err) }

	client.get(link).assert_not_found()
}

fn test_browsers_upload_to_temporary_upload_urls() {
	client := storage_app()

	answer := client.get('/api/upload-url').assert_ok().body()
	method := answer.all_before(' ')
	link := answer.all_after(' ')
	assert method == 'PUT'

	// The body is held to the uploads limit, not the smaller limit on
	// other bodies.
	video := 'v'.repeat(3 << 20)
	client.request('PUT', link, body: video).assert_no_content()
	client.disk('local').assert_contents('incoming/video.mp4', video)

	// The body is stored as sent whatever its type, even one that other
	// routes parse as input, such as curl's default form type.
	for kind in ['application/x-www-form-urlencoded', 'application/json', 'multipart/form-data'] {
		client.request('PUT', link,
			body:    png + '%zz' + video
			headers: {
				'Content-Type': kind
			}
		).assert_no_content()
		client.disk('local').assert_contents('incoming/video.mp4', png + '%zz' + video)
	}

	client.request('PUT', link, body: video).assert_no_content()
	client.request('PUT', link, body: 'v'.repeat(17 << 20)).assert_status(413)
	client.request('PUT', '/storage/private/local/incoming/video.mp4', body: 'x').assert_not_found()
	client.disk('local').assert_contents('incoming/video.mp4', video)
}

fn test_downloads_from_disks() {
	client := storage_app()

	client.get('/api/invoice').assert_not_found()

	client.disk('local').put(context.background(), 'invoices/1.pdf', '%PDF-1.7 invoice'.bytes()) or {
		panic(err)
	}
	client.get('/api/invoice').assert_ok().assert_header('Content-Disposition', 'attachment; filename="Invoice.pdf"').assert_header('Content-Type',
		'application/pdf').assert_header('Content-Security-Policy', "sandbox; default-src 'none'").assert_see('%PDF-1.7 invoice')

	res := client.get('/api/invoice', headers: {
		'Range': 'bytes=9-15'
	}).assert_status(206)
	assert res.body() == 'invoice'
}

fn test_routes_win_over_mounts() {
	client := storage_app()
	client.disk('public').put(context.background(), 'taken', 'the file'.bytes()) or { panic(err) }

	client.get('/storage/taken').assert_ok().assert_see('the route')
	client.post('/storage/taken', {}).assert_status(405)
}

fn test_invalid_disks_stop_the_application() {
	laravel.new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		testing:   true
		configure: fn (mut cfg config.Config, mut env config.Env) {
			cfg.filesystems.default = 's3'
		}
	}) or {
		assert err.msg().contains('FILESYSTEM_DISK is set to "s3", which isn\'t a disk'), err.msg()
		return
	}
	assert false, 'laravel.new started with a default disk that does not exist'
}

// A faked S3 disk needs no credentials, and its URLs still work.
fn test_fake_s3_disks() {
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn (mut cfg config.Config, mut env config.Env) {
			cfg.filesystems.disks['s3'] = config.S3Disk{
				bucket: 'acme'
			}
		}
	}, fake_disks: ['s3'])
	disk := client.disk('s3')
	disk.put(context.background(), 'exports/orders.csv', 'id\n1\n'.bytes()) or { panic(err) }

	link := disk.url(context.background(), 'exports/orders.csv') or { panic(err) }
	assert link == 'http://localhost/s3/exports/orders.csv'
	client.get('/s3/exports/orders.csv').assert_ok().assert_see('id\n1\n')
	disk.assert_contents('exports/orders.csv', 'id\n1\n')
}

// Without names, fake_disks fakes the default disk, as Storage::fake() does.
fn test_fake_disks_without_names_fakes_the_default_disk() {
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn (mut cfg config.Config, mut env config.Env) {
			cfg.filesystems.disks['s3'] = config.S3Disk{
				bucket: 'acme'
			}
			cfg.filesystems.default = 's3'
		}
	}, fake_disks: []string{})
	client.disk('s3').put(context.background(), 'exports/orders.csv', 'id\n1\n'.bytes()) or {
		panic('putting a file on the faked default disk: ${err}')
	}
	client.get('/s3/exports/orders.csv').assert_ok().assert_see('id\n1\n')
}

fn test_fake_disks_fakes_a_disk_that_configure_adds() {
	root := os.join_path(os.temp_dir(), 'laraveltest-vault-${rand.ulid()}')
	os.mkdir_all(root) or { panic(err) }
	defer {
		os.rmdir_all(root) or {}
	}
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn [root] (mut cfg config.Config, mut env config.Env) {
			cfg.filesystems.disks['vault'] = config.LocalDisk{
				root:   root
				mount:  '/vault-files'
				public: true
			}
		}
	}, fake_disks: ['vault'])
	client.disk('vault').put(client.context(), 'probe.txt', 'probe'.bytes()) or { panic(err) }

	client.disk('vault').assert_contents('probe.txt', 'probe')
	client.get('/vault-files/probe.txt').assert_ok().assert_see('probe')
	entries := os.ls(root) or { panic(err) }
	assert entries.len == 0, "the vault disk's real root holds ${entries}, want nothing"
}

fn test_fake_disks_fails_for_a_disk_that_does_not_exist() {
	try_new(laravel.Options{
		root: '/nonexistent-laravel-root'
	}, fake_disks: ['vault']) or {
		assert err.msg() == "laraveltest: there's no disk named vault to fake in config.filesystems.disks"
		return
	}
	assert false, 'try_new faked a disk that does not exist'
}

fn test_closing_the_client_removes_faked_disks() {
	mut client := storage_app()
	client.disk('local').put(client.context(), 'note.txt', 'hi'.bytes()) or { panic(err) }
	dirs := client.disk_dirs.clone()
	assert dirs.len == 2
	assert dirs.all(os.is_dir(it))
	client.close()
	assert !dirs.any(os.exists(it))
}

// ArchiveReport is a job that writes a report to the default disk.
struct ArchiveReport {}

fn (j ArchiveReport) handle(ctx context.Context) ! {
	storage.put(ctx, 'reports/job.csv', 'from the job'.bytes())!
}

fn test_disks_are_reached_from_a_job_and_a_tests_context() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
		jobs: [queue.job[ArchiveReport]()]
	}, fake_disks: ['local', 'public'])
	ctx := client.context()

	queuetest.attempt(ctx, ArchiveReport{}, 1).assert_succeeded()
	storage.use('public').put(ctx, 'avatars/1.png', png.bytes()) or { panic(err) }
	storage.copy_to_disk(ctx, 'reports/job.csv', storage.use('public'), 'reports/copy.csv') or {
		panic(err)
	}

	client.disk('local').assert_contents('reports/job.csv', 'from the job')
	client.disk('local').assert_missing('avatars/1.png')
	client.disk('public').assert_contents('avatars/1.png', png)
	client.disk('public').assert_contents('reports/copy.csv', 'from the job')
	link := storage.use('public').url(ctx, 'avatars/1.png') or { panic(err) }
	assert link == 'http://localhost/storage/avatars/1.png', 'url outside a request = ${link}, want the file at APP_URL'
}

// A faked Laravel Cloud bucket keeps its bucket's visibility: a private
// bucket's files have only temporary URLs.
fn test_fake_cloud_buckets() {
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn (mut cfg config.Config, mut env config.Env) {
			cfg.filesystems.disks['private'] = config.CloudDisk{
				bucket: 'fls-private'
			}
			cfg.filesystems.disks['avatars'] = config.CloudDisk{
				bucket: 'fls-public'
				url:    'https://fls-public.laravel.cloud'
			}
		}
	}, fake_disks: ['private', 'avatars'])
	ctx := client.context()
	private := client.disk('private')
	avatars := client.disk('avatars')
	private.put(ctx, 'invoices/1.pdf', '%PDF'.bytes()) or { panic(err) }
	avatars.put(ctx, '1.png', 'png'.bytes()) or { panic(err) }

	if _ := private.url(ctx, 'invoices/1.pdf') {
		assert false, 'url on a faked private bucket succeeded'
	} else {
		assert err is storage.Unsupported, 'url on a faked private bucket = ${err}, want storage.Unsupported'
	}
	client.get('/private/invoices/1.pdf').assert_not_found()
	link := private.temporary_url(ctx, 'invoices/1.pdf', time.minute) or { panic(err) }
	client.get(link).assert_ok().assert_see('%PDF')

	public_link := avatars.url(ctx, '1.png') or { panic(err) }
	assert public_link == 'http://localhost/avatars/1.png'
	client.get('/avatars/1.png').assert_ok().assert_see('png')
}

struct Prefs {
	theme string
}

fn test_storage_json_decodes_stored_object() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
	}, fake_disks: ['local'])
	storage.put(client.context(), 'prefs.json', '{"theme":"dark"}'.bytes()) or { panic(err) }
	got := storage.json[Prefs](client.context(), 'prefs.json') or { panic(err) }
	assert got.theme == 'dark'

	meta := storage.stat(client.context(), 'prefs.json') or { panic(err) }
	assert meta.size == i64('{"theme":"dark"}'.len)

	root := os.join_path(os.temp_dir(), 'laraveltest-built-${rand.ulid()}')
	defer {
		os.rmdir_all(root) or {}
	}
	built := storage.build(client.context(), config.LocalDisk{ root: root }) or {
		panic('storage.build = ${err}')
	}
	built.put(client.context(), 'note.txt', 'hi'.bytes()) or { panic('built.put = ${err}') }
	raw := built.get(client.context(), 'note.txt') or { panic('built.get = ${err}') }
	assert raw.bytestr() == 'hi'
}

// A single byte range is answered with 206, and one past the end with 416.
fn test_disk_files_answer_byte_ranges() {
	client := storage_app()
	client.disk('public').put(client.context(), 'notes.txt', '0123456789'.bytes()) or { panic(err) }

	client.get('/storage/notes.txt', headers: {
		'Range': 'bytes=-3'
	}).assert_status(206).assert_header('Content-Range', 'bytes 7-9/10').assert_see('789')
	client.get('/storage/notes.txt', headers: {
		'Range': 'bytes=4-'
	}).assert_status(206).assert_header('Content-Range', 'bytes 4-9/10')
	client.get('/storage/notes.txt', headers: {
		'Range': 'bytes=20-30'
	}).assert_status(416).assert_header('Content-Range', 'bytes */10')
	client.get('/storage/notes.txt').assert_ok().assert_header('Accept-Ranges', 'bytes').assert_see('0123456789')
}

// The exact UTF-8 name goes beside an ASCII fallback, as the Go port's
// contentDisposition writes them.
fn test_downloads_name_files_in_utf8() {
	client := new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/report', fn (mut r web.Request) web.Response {
					return web.disk_download(storage.from(r.ctx), 'r.txt', 'Résumé "final".txt')
				})
			}
		}
	}, fake_disks: ['local'])
	client.disk('local').put(client.context(), 'r.txt', 'cv'.bytes()) or { panic(err) }
	client.get('/report').assert_ok().assert_header('Content-Disposition', 'attachment; filename="R_sum_ _final_.txt"; filename*=UTF-8\'\'R%C3%A9sum%C3%A9%20%22final%22.txt').assert_header('Content-Type',
		'text/plain; charset=utf-8')
}
