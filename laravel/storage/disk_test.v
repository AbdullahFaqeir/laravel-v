// The Go port's storage disk tests, on local disks and an in-memory S3.
module storage

import context
import crypto.rand
import os
import sync
import time
import laravel.config
import laravel.httptest
import laravel.log

fn ctx() context.Context {
	return context.background()
}

fn temp_dir() string {
	dir := os.join_path(os.temp_dir(), 'storage_test_${os.getpid()}_${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn open_test(disks map[string]config.Disk) Disk {
	return new(config.Filesystems{
		default: 'main'
		disks:   disks
	}, temp_dir(), log.discard()) or { panic(err) }
}

// FakeS3 is an in-memory, path-style S3 for one bucket: objects, listings,
// ranges, copies and multipart uploads.
@[heap]
struct FakeS3 {
	bucket string
mut:
	mu      &sync.Mutex = sync.new_mutex()
	objects map[string][]u8
	uploads map[string]map[int][]u8
	next    int
	server  &httptest.Server = unsafe { nil }
}

fn fake_s3(bucket string) &FakeS3 {
	mut s := &FakeS3{
		bucket: bucket
	}
	s.server = httptest.new_server(fn [mut s] (mut w httptest.ResponseWriter, r &httptest.Request) {
		s.handle(mut w, r)
	}) or { panic(err) }
	return s
}

fn (s &FakeS3) config() config.S3Disk {
	return config.S3Disk{
		bucket:      s.bucket
		region:      'us-east-1'
		endpoint:    s.server.url
		path_style:  true
		credentials: config.AWSCredentials{
			access_key_id:     'AKID'
			secret_access_key: 'secret'
		}
	}
}

fn unescape_path(s string) string {
	mut out := []u8{}
	mut i := 0
	for i < s.len {
		if s[i] == `%` && i + 2 < s.len {
			out << u8(s[i + 1..i + 3].parse_uint(16, 8) or { 0 })
			i += 3
			continue
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

fn (mut s FakeS3) handle(mut w httptest.ResponseWriter, r &httptest.Request) {
	prefix := '/' + s.bucket + '/'
	if !r.path.starts_with(prefix) && r.path != '/' + s.bucket {
		w.write_header(404)
		w.write_string('<Error><Code>NoSuchBucket</Code></Error>')
		return
	}
	key := if r.path.starts_with(prefix) { unescape_path(r.path[prefix.len..]) } else { '' }
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if r.method == 'GET' && r.query_value('list-type') == '2' {
		list_prefix := r.query_value('prefix')
		delimiter := r.query_value('delimiter')
		mut max_keys := r.query_value('max-keys').int()
		if max_keys <= 0 {
			max_keys = 1000
		}
		mut keys := []string{}
		mut prefixes := map[string]bool{}
		for k, _ in s.objects {
			if !k.starts_with(list_prefix) {
				continue
			}
			if delimiter != '' {
				rest := k[list_prefix.len..]
				if i := rest.index(delimiter) {
					prefixes[k[..list_prefix.len + i + delimiter.len]] = true
					continue
				}
			}
			keys << k
		}
		keys.sort()
		if keys.len > max_keys {
			keys = keys[..max_keys].clone()
		}
		mut body := '<ListBucketResult><Prefix>${list_prefix}</Prefix>'
		for k in keys {
			body += '<Contents><Key>${k}</Key></Contents>'
		}
		mut sorted := prefixes.keys()
		sorted.sort()
		for p in sorted {
			body += '<CommonPrefixes><Prefix>${p}</Prefix></CommonPrefixes>'
		}
		w.write_string(body + '<IsTruncated>false</IsTruncated></ListBucketResult>')
		return
	}
	if r.method == 'POST' && r.query.contains('uploads') {
		s.next++
		id := 'upload-${s.next}'
		s.uploads[id] = map[int][]u8{}
		w.write_string('<InitiateMultipartUploadResult><UploadId>${id}</UploadId></InitiateMultipartUploadResult>')
		return
	}
	upload_id := r.query_value('uploadId')
	if r.method == 'PUT' && upload_id != '' {
		if upload_id !in s.uploads {
			w.write_header(404)
			return
		}
		mut parts := s.uploads[upload_id].clone()
		parts[r.query_value('partNumber').int()] = r.body.clone()
		s.uploads[upload_id] = parts
		w.set_header('ETag', '"part-${r.query_value('partNumber')}"')
		return
	}
	if r.method == 'POST' && upload_id != '' {
		if upload_id !in s.uploads {
			w.write_header(404)
			return
		}
		parts := s.uploads[upload_id].clone()
		mut numbers := parts.keys()
		numbers.sort()
		mut data := []u8{}
		for n in numbers {
			data << parts[n] or { []u8{} }
		}
		s.objects[key] = data
		s.uploads.delete(upload_id)
		w.write_string('<CompleteMultipartUploadResult><Key>${key}</Key></CompleteMultipartUploadResult>')
		return
	}
	if r.method == 'DELETE' && upload_id != '' {
		s.uploads.delete(upload_id)
		w.write_header(204)
		return
	}
	match r.method {
		'PUT' {
			source := r.header_value('X-Amz-Copy-Source')
			if source != '' {
				from := unescape_path(source.all_after('/' + s.bucket + '/'))
				data := s.objects[from] or {
					w.write_header(404)
					w.write_string('<Error><Code>NoSuchKey</Code></Error>')
					return
				}
				s.objects[key] = data.clone()
				w.write_string('<CopyObjectResult></CopyObjectResult>')
				return
			}
			s.objects[key] = r.body.clone()
		}
		'HEAD' {
			data := s.objects[key] or {
				w.write_header(404)
				return
			}
			w.set_header('X-Length', data.len.str())
			w.write_string(data.bytestr())
		}
		'GET' {
			data := s.objects[key] or {
				w.write_header(404)
				w.write_string('<Error><Code>NoSuchKey</Code></Error>')
				return
			}
			range := r.header_value('Range')
			if range != '' {
				spec := range.all_after('bytes=')
				start := spec.all_before('-').int()
				end := spec.all_after('-').int()
				w.set_header('Content-Range', 'bytes ${start}-${end}/${data.len}')
				w.write_header(206)
				w.write(data[start..end + 1])
				return
			}
			w.write(data)
		}
		'DELETE' {
			s.objects.delete(key)
			w.write_header(204)
		}
		else {
			w.write_header(405)
		}
	}
}

struct TestDisk {
	name string
	disk Disk
	dir  string
}

// each_disk is a local disk and the in-memory S3, each with a directory of
// its own to work in.
fn each_disk() []TestDisk {
	mut s3 := fake_s3('laravel')
	return [
		TestDisk{'local', open_test({
			'main': config.Disk(config.LocalDisk{
				root: temp_dir()
			})
		}), 'run'},
		TestDisk{'s3', open_test({
			'main': config.Disk(s3.config())
		}), 'run-' + random_text()},
	]
}

fn test_reading_and_writing() {
	for t in each_disk() {
		disk := t.disk
		path := t.dir + '/reports/monthly.csv'

		disk.put(ctx(), path, 'name,total\nTaylor,42\n'.bytes())!
		disk.put(ctx(), path, 'name,total\nTaylor,43\n'.bytes())!

		got := disk.get(ctx(), path)!
		assert got.bytestr() == 'name,total\nTaylor,43\n', t.name

		metadata := disk.stat(ctx(), path)!
		assert metadata.size == 21, t.name
		if t.name == 'local' {
			assert metadata.content_type.starts_with('text/csv'), metadata.content_type
			assert time.now() - metadata.last_modified < time.minute
		}
		assert disk.exists(ctx(), path)!
		assert disk.missing(ctx(), t.dir + '/reports/annual.csv')!

		disk.delete(ctx(), path)!
		disk.delete(ctx(), path)!
		disk.get(ctx(), path) or {
			assert is_not_exist(err), '${t.name}: ${err.msg()}'
			continue
		}
		assert false, t.name
	}
}

fn test_invalid_paths() {
	disk := open_test({
		'main': config.Disk(config.LocalDisk{
			root: temp_dir()
		})
	})

	for path in ['/etc/passwd', '../secrets.txt', 'reports/../../secrets.txt', '', 'a\\b', 'a\x00b',
		'.laravel-storage-123'] {
		disk.put(ctx(), path, 'x'.bytes()) or {
			assert is_invalid(err), '${path}: ${err.msg()}'
			continue
		}
		assert false, 'put(${path}) succeeded'
	}

	disk.put(ctx(), './reports//monthly.csv', 'x'.bytes())!
	assert disk.exists(ctx(), 'reports/monthly.csv')!
}

struct Settings {
	theme string
}

fn test_read_limits() {
	for t in each_disk() {
		disk := t.disk
		disk.put(ctx(), t.dir + '/settings.json', '{"theme":"dark"}'.bytes())!

		disk.get_with_limit(ctx(), t.dir + '/settings.json', 10) or { assert err is TooLarge }
		settings := disk.json[Settings](ctx(), t.dir + '/settings.json')!
		assert settings.theme == 'dark'
	}
}

// A stream larger than S3's part size goes up in parts, and a read that
// seeks asks S3 for the rest of the file from there.
fn test_streaming_large_files() {
	for t in each_disk() {
		disk := t.disk
		contents := rand.bytes((17 << 20) + 5)!
		mut reader := bytes_reader(contents)

		disk.write_stream(ctx(), t.dir + '/export.bin', mut reader)!

		mut file := disk.read_stream(ctx(), t.dir + '/export.bin')!
		defer {
			file.close()
		}
		assert file.size == contents.len, t.name
		file.seek(9 << 20, 0)!
		rest := file.read_all()!
		assert rest == contents[9 << 20..], t.name
	}
}

fn sorted(list []string) []string {
	mut out := list.clone()
	out.sort()
	return out
}

fn test_directories() {
	for t in each_disk() {
		disk := t.disk
		dir := t.dir
		for path in ['a.txt', 'b/c.txt', 'b/d/e.txt'] {
			disk.put(ctx(), dir + '/' + path, path.bytes())!
		}
		disk.make_directory(ctx(), dir + '/empty')!
		in_dir := fn [dir] (paths []string) []string {
			return paths.map(dir + '/' + it)
		}

		assert sorted(disk.files(ctx(), dir)!) == in_dir(['a.txt']), t.name
		assert sorted(disk.all_files(ctx(), dir)!) == in_dir(['a.txt', 'b/c.txt', 'b/d/e.txt']), t.name
		assert sorted(disk.directories(ctx(), dir)!) == in_dir(['b', 'empty']), t.name
		assert sorted(disk.all_directories(ctx(), dir)!) == in_dir(['b', 'b/d', 'empty']), t.name

		assert disk.directory_exists(ctx(), dir + '/b')!
		disk.delete_directory(ctx(), dir + '/b')!
		assert sorted(disk.all_files(ctx(), dir)!) == in_dir(['a.txt']), t.name
		assert !disk.directory_exists(ctx(), dir + '/b')!
	}
}

fn test_copying_and_moving() {
	for t in each_disk() {
		disk := t.disk
		dir := t.dir
		disk.put(ctx(), dir + '/annual.pdf', 'report'.bytes())!

		disk.copy(ctx(), dir + '/annual.pdf', dir + '/archive/annual.pdf')!
		disk.move(ctx(), dir + '/archive', dir + '/relocated') or {
			assert is_not_exist(err), '${t.name}: ${err.msg()}'
		}
		disk.move(ctx(), dir + '/annual.pdf', dir + '/moved/annual.pdf')!

		for path, want in {
			'annual.pdf':         false
			'archive/annual.pdf': true
			'moved/annual.pdf':   true
		} {
			assert disk.exists(ctx(), dir + '/' + path)! == want, '${t.name}: ${path}'
		}
		disk.move(ctx(), dir + '/moved/annual.pdf', dir + '/moved/annual.pdf') or {
			assert is_invalid(err), '${t.name}: ${err.msg()}'
		}
		assert disk.get(ctx(), dir + '/moved/annual.pdf')!.bytestr() == 'report'
	}
}

fn test_transfers_between_disks() {
	disk := open_test({
		'main':  config.Disk(config.LocalDisk{
			root: temp_dir()
		})
		'other': config.Disk(config.LocalDisk{
			root: temp_dir()
		})
	})
	other := disk.disk('other')
	disk.put(ctx(), 'reports/annual.pdf', 'report'.bytes())!

	disk.copy_to_disk(ctx(), 'reports/annual.pdf', other, '')!
	disk.move_to_disk(ctx(), 'reports/annual.pdf', other, 'archive/annual.pdf')!

	assert !disk.exists(ctx(), 'reports/annual.pdf')!
	for path in ['reports/annual.pdf', 'archive/annual.pdf'] {
		assert other.get(ctx(), path)!.bytestr() == 'report'
	}
}

fn test_files_read_as_they_are_needed() {
	disk := open_test({
		'main': config.Disk(config.LocalDisk{
			root: temp_dir()
		})
	})
	disk.put(ctx(), 'invoices/1.pdf', '%PDF'.bytes())!

	mut file := disk.read_stream(ctx(), 'invoices/1.pdf')!
	assert file.read_all()!.bytestr() == '%PDF' && file.name() == '1.pdf' && file.size == 4
	file.close()
	disk.read_stream(ctx(), 'invoices/2.pdf') or { assert is_not_exist(err) }
	disk.read_stream(ctx(), '../secrets') or { assert is_invalid(err) }
}

fn test_s3_urls() {
	mut s3 := fake_s3('laravel')
	cfg := s3.config()
	disk := open_test({
		'main': config.Disk(cfg)
	})
	path := 'run-' + random_text() + '/invoices/1 2.pdf'
	disk.put(ctx(), path, '%PDF'.bytes())!

	assert disk.url(ctx(), path)! == cfg.endpoint + '/' + cfg.bucket + '/' + path.replace(' ', '%20')
	temporary := disk.temporary_url(ctx(), path, 5 * time.minute)!
	assert temporary.starts_with(cfg.endpoint + '/laravel/' + path.replace(' ', '%20') + '?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKID%2F'), temporary
	upload := disk.temporary_upload_url(ctx(), path + '.new', 5 * time.minute)!
	assert upload.method == 'PUT'
	disk.temporary_url(ctx(), path, 8 * 24 * time.hour) or {
		assert err.msg().contains('a second to a week')
		return
	}
	assert false
}

fn test_s3_copies_inside_s3() {
	mut s3 := fake_s3('laravel')
	disk := open_test({
		'main':  config.Disk(s3.config())
		'local': config.Disk(config.LocalDisk{
			root: temp_dir()
		})
	})
	dir := 'run-' + random_text()
	disk.put(ctx(), dir + '/a.txt', 'a'.bytes())!

	disk.copy(ctx(), dir + '/a.txt', dir + '/b.txt')!
	disk.move_to_disk(ctx(), dir + '/b.txt', disk.disk('local'), 'b.txt')!

	assert disk.disk('local').get(ctx(), 'b.txt')!.bytestr() == 'a'
	assert disk.missing(ctx(), dir + '/b.txt')!
}

fn through(promotion config.Promotion, primary config.Disk) (Disk, Disk, Disk) {
	disk := open_test({
		'main':     config.Disk(config.ReadThroughDisk{
			primary:   'primary'
			fallback:  'fallback'
			promotion: promotion
		})
		'primary':  primary
		'fallback': config.Disk(config.LocalDisk{
			root: temp_dir()
		})
	})
	disk.disk('fallback').put(ctx(), 'old.txt', 'old'.bytes()) or { panic(err) }
	return disk, disk.disk('primary'), disk.disk('fallback')
}

fn test_read_through_disks() {
	// A read from the fallback copies the file to the primary.
	mut disk, mut primary, mut fallback := through(.best_effort, config.LocalDisk{
		root: temp_dir()
	})
	assert disk.get(ctx(), 'old.txt')!.bytestr() == 'old'
	assert primary.get(ctx(), 'old.txt')!.bytestr() == 'old'

	// never leaves the file on the fallback.
	disk, primary, fallback = through(.never, config.LocalDisk{
		root: temp_dir()
	})
	assert disk.get(ctx(), 'old.txt')!.bytestr() == 'old'
	assert !primary.exists(ctx(), 'old.txt')!

	// A directory where the file would go makes the copy fail.
	broken := temp_dir()
	os.mkdir_all(os.join_path(broken, 'old.txt', 'x'))!

	// A copy that fails still returns the file.
	disk, _, _ = through(.best_effort, config.LocalDisk{
		root: broken
	})
	assert disk.get(ctx(), 'old.txt')!.bytestr() == 'old'

	// required fails the read when the copy fails.
	disk, _, _ = through(.required, config.LocalDisk{
		root: broken
	})
	if _ := disk.get(ctx(), 'old.txt') {
		assert false, 'get succeeded'
	}

	// Writes go to the primary and deletes remove both copies.
	disk, primary, fallback = through(.never, config.LocalDisk{
		root: temp_dir()
	})
	disk.put(ctx(), 'new.txt', 'new'.bytes())!
	assert primary.exists(ctx(), 'new.txt')!
	primary.put(ctx(), 'old.txt', 'newer'.bytes())!
	disk.delete(ctx(), 'old.txt')!
	assert !primary.exists(ctx(), 'old.txt')!
	assert !fallback.exists(ctx(), 'old.txt')!
}

fn test_invalid_configuration() {
	new(config.Filesystems{
		default: 'missing'
		disks:   {
			'a':     config.Disk(config.LocalDisk{
				root:  'a'
				mount: '/files'
			})
			'b':     config.LocalDisk{
				root:  'b'
				mount: '/files'
			}
			'c':     config.LocalDisk{
				root:  'c'
				mount: 'files/'
			}
			'loop':  config.ReadThroughDisk{
				primary:  'loop'
				fallback: 'a'
			}
			's3':    config.S3Disk{
				bucket:   'acme'
				endpoint: 'objects.example.com'
			}
			'empty': config.LocalDisk{}
		}
	}, temp_dir(), log.discard()) or {
		for problem in ['the a and b disks both mount /files', 'the mount "files/" isn\'t a URL path',
			'the loop disk: a read-through cycle reaches the loop disk again',
			'"objects.example.com" isn\'t an HTTP or HTTPS URL', 'a local disk needs a root',
			'FILESYSTEM_DISK is set to "missing"'] {
			assert err.msg().contains(problem), 'the error doesn\'t say ${problem}:\n${err.msg()}'
		}
		return
	}
	assert false
}

// A disk without keys signs with what the default AWS chain finds; when it
// finds nothing, its operations fail saying where it looked.
fn test_s3_disks_without_keys_use_the_default_chain() {
	for name in ['AWS_ACCESS_KEY_ID', 'AWS_SECRET_ACCESS_KEY', 'AWS_PROFILE', 'AWS_CONFIG_FILE',
		'AWS_SHARED_CREDENTIALS_FILE', 'AWS_WEB_IDENTITY_TOKEN_FILE', 'AWS_ROLE_ARN',
		'AWS_CONTAINER_CREDENTIALS_RELATIVE_URI', 'AWS_CONTAINER_CREDENTIALS_FULL_URI'] {
		os.unsetenv(name)
	}
	home := os.getenv('HOME')
	os.setenv('HOME', temp_dir(), true)
	os.setenv('AWS_EC2_METADATA_DISABLED', 'true', true)
	defer {
		os.setenv('HOME', home, true)
	}
	disk := open_test({
		'main': config.Disk(config.S3Disk{
			bucket: 'acme'
			region: 'us-east-1'
		})
	})

	disk.put(ctx(), 'a.txt', 'a'.bytes()) or {
		assert err.msg().contains('no credentials found') && err.msg().contains("AWS_ACCESS_KEY_ID isn't set"), err.msg()
	}
	disk.temporary_url(ctx(), 'a.txt', time.minute) or {
		assert err.msg().contains('no credentials found'), err.msg()
		return
	}
	assert false
}

// A disk without a region uses the one AWS finds, such as AWS_REGION.
fn test_s3_disks_without_a_region_use_the_one_aws_finds() {
	os.setenv('AWS_REGION', 'ap-south-1', true)
	defer {
		os.unsetenv('AWS_REGION')
	}
	disk := open_test({
		'main': config.Disk(config.S3Disk{
			bucket:      'acme'
			credentials: config.AWSCredentials{
				access_key_id:     'AKID'
				secret_access_key: 'secret'
			}
		})
	})

	assert disk.url(ctx(), 'invoices/1.pdf')! == 'https://acme.s3.ap-south-1.amazonaws.com/invoices/1.pdf'
	assert disk.temporary_url(ctx(), 'invoices/1.pdf', time.minute)!.contains('%2Fap-south-1%2Fs3%2Faws4_request')
}

// S3 reads a + in an object's path as a space, so a public URL escapes it,
// as the requests the disk signs do.
fn test_s3_urls_escape_plus_signs() {
	keys := config.AWSCredentials{
		access_key_id:     'AKID'
		secret_access_key: 'secret'
	}
	disk := open_test({
		'main': config.Disk(config.S3Disk{
			bucket:      'acme'
			region:      'us-east-1'
			credentials: keys
		})
		'cdn':  config.S3Disk{
			bucket:      'acme'
			region:      'us-east-1'
			url:         'https://cdn.example.com'
			credentials: keys
		}
	})

	assert disk.url(ctx(), 'photos/a+b 1.jpg')! == 'https://acme.s3.us-east-1.amazonaws.com/photos/a%2Bb%201.jpg'
	assert disk.disk('cdn').url(ctx(), 'photos/a+b 1.jpg')! == 'https://cdn.example.com/photos/a%2Bb%201.jpg'
	assert disk.temporary_url(ctx(), 'photos/a+b 1.jpg', time.minute)!.starts_with('https://acme.s3.us-east-1.amazonaws.com/photos/a%2Bb%201.jpg?')
}

// A Laravel Cloud bucket's visibility covers its files, so only a public
// bucket has public URLs, and one missing its keys fails each operation
// rather than stopping the application.
fn test_cloud_buckets_without_the_network() {
	keys := config.AWSCredentials{
		access_key_id:     'key'
		secret_access_key: 'secret'
	}
	endpoint := 'https://account.r2.cloudflarestorage.com'
	disk := open_test({
		'main':    config.Disk(config.CloudDisk{
			bucket:      'fls-private'
			endpoint:    endpoint
			credentials: keys
		})
		'avatars': config.CloudDisk{
			bucket:      'fls-public'
			endpoint:    endpoint
			credentials: keys
			url:         'https://fls-public.laravel.cloud/'
		}
		'unset':   config.CloudDisk{
			bucket:   'fls-unset'
			endpoint: endpoint
		}
	})

	disk.url(ctx(), 'invoices/1.pdf') or {
		assert err is Unsupported && err.msg().contains('private bucket'), err.msg()
	}
	assert disk.disk('avatars').url(ctx(), 'avatars/1 2.png')! == 'https://fls-public.laravel.cloud/avatars/1%202.png'
	temporary := disk.temporary_url(ctx(), 'invoices/1.pdf', 5 * time.minute)!
	assert temporary.starts_with(endpoint + '/fls-private/invoices/1.pdf?') && temporary.contains('%2Fauto%2Fs3%2Faws4_request'), temporary
	if _ := disk.temporary_url(ctx(), 'invoices/1.pdf', 8 * 24 * time.hour) {
		assert false
	}
	disk.disk('unset').put(ctx(), 'a.txt', 'a'.bytes()) or {
		assert err.msg().contains('Laravel Cloud dashboard'), err.msg()
		return
	}
	assert false
}

fn test_s3_delete_directory_removes_nested_empty_directories() {
	mut s3 := fake_s3('acme')
	disk := open_test({
		'main': config.Disk(s3.config())
	})

	disk.make_directory(ctx(), 'reports/2025/empty')!
	disk.put(ctx(), 'reports/2025/a.txt', 'a'.bytes())!
	disk.delete_directory(ctx(), 'reports/2025')!

	assert !disk.directory_exists(ctx(), 'reports/2025')!
	assert !disk.directory_exists(ctx(), 'reports/2025/empty')!
	assert disk.all_directories(ctx(), 'reports')!.len == 0
}

fn test_s3_transfer_between_endpoints_with_the_same_bucket_name() {
	mut source := fake_s3('uploads')
	mut target_s3 := fake_s3('uploads')
	source_cfg := source.config()
	alias_cfg := config.S3Disk{
		...source_cfg
		endpoint: source_cfg.endpoint + '/'
	}
	disk := open_test({
		'main':   config.Disk(source_cfg)
		'target': target_s3.config()
		'alias':  alias_cfg
	})
	target := disk.disk('target')

	disk.put(ctx(), 'avatars/1.png', 'png-1'.bytes())!
	disk.put(ctx(), 'avatars/2.png', 'png-2'.bytes())!

	disk.copy_to_disk(ctx(), 'avatars/1.png', target, '')!
	assert target.get(ctx(), 'avatars/1.png')!.bytestr() == 'png-1'
	disk.move_to_disk(ctx(), 'avatars/2.png', target, '')!
	assert target.get(ctx(), 'avatars/2.png')!.bytestr() == 'png-2'
	assert !disk.exists(ctx(), 'avatars/2.png')!

	disk.copy_to_disk(ctx(), 'avatars/1.png', disk.disk('alias'), '') or {
		assert is_invalid(err), err.msg()
		return
	}
	assert false
}

fn test_s3_base_urls_follow_the_region_once_it_is_found() {
	mut opened := new_s3(config.S3Disk{
		bucket:      'acme'
		region:      'us-east-1'
		credentials: config.AWSCredentials{
			access_key_id:     'AKID'
			secret_access_key: 'secret'
		}
	})!
	disk := Disk{
		name:     's3'
		resolved: true
		driver:   opened
	}
	assert disk.url(ctx(), 'invoices/1.pdf')! == 'https://acme.s3.us-east-1.amazonaws.com/invoices/1.pdf'

	if mut opened is S3 {
		opened.region = fn () string {
			return 'eu-west-1'
		}
	}
	assert disk.url(ctx(), 'invoices/1.pdf')! == 'https://acme.s3.eu-west-1.amazonaws.com/invoices/1.pdf'
	signed := disk.temporary_url(ctx(), 'invoices/1.pdf', time.minute)!
	assert signed.starts_with('https://acme.s3.eu-west-1.amazonaws.com/invoices/1.pdf?')
		&& signed.contains('%2Feu-west-1%2Fs3%2Faws4_request')
}
