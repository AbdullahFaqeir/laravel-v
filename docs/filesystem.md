# File Storage

- [Introduction](#introduction)
- [Configuration](#configuration)
    - [The Local Disks](#the-local-disks)
    - [The Public Disk](#the-public-disk)
    - [Amazon S3 Compatible Filesystems](#amazon-s3-compatible-filesystems)
    - [Laravel Cloud Buckets](#laravel-cloud-buckets)
- [Obtaining Disk Instances](#obtaining-disk-instances)
- [Retrieving Files](#retrieving-files)
    - [Downloading Files](#downloading-files)
    - [File URLs](#file-urls)
    - [Temporary URLs](#temporary-urls)
    - [File Metadata](#file-metadata)
- [Storing Files](#storing-files)
    - [File Uploads](#file-uploads)
    - [Copying and Moving Files](#copying-and-moving-files)
- [Deleting Files](#deleting-files)
- [Directories](#directories)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

`laravel.storage` gives the same API to local files, S3-compatible
buckets and Laravel Cloud's buckets, so switching between them is a
setting, not a rewrite.

<a name="configuration"></a>
## Configuration

`FILESYSTEM_DISK` names the default disk (`local`). Disks are configured
in `config.filesystems`, from the environment:

| Disk | Where |
| --- | --- |
| `local` | `storage/app/private`, private files |
| `public` | `storage/app/public`, files anyone may download |
| `s3` | The bucket `AWS_BUCKET` names, when it's set |

<a name="the-local-disks"></a>
### The Local Disks

Paths are checked, so none leaves its disk; a local disk refuses symlinks
out of its root, and writes through a temporary file it renames into
place.

```v
storage.put(r, 'example.txt', 'Contents'.bytes())!
```

<a name="the-public-disk"></a>
### The Public Disk

The application serves each local disk at a mount, after its routes: the
public disk's files at `/storage`, freely, and the local disk's at
`/storage/private/local`, only through temporary URLs.

<a name="amazon-s3-compatible-filesystems"></a>
### Amazon S3 Compatible Filesystems

```ini
AWS_ACCESS_KEY_ID=your-key
AWS_SECRET_ACCESS_KEY=your-secret
AWS_DEFAULT_REGION=us-east-1
AWS_BUCKET=your-bucket
AWS_URL=
AWS_ENDPOINT=
AWS_USE_PATH_STYLE_ENDPOINT=false
```

Without keys, the AWS SDKs' credential chain is used: the shared config
and credentials files, a web identity token, the ECS container endpoint
and the EC2 instance metadata service. Requests are signed with
Signature Version 4, large files upload in 8 MiB parts, and streams read
ranges as they need them. `AWS_ENDPOINT` points at another S3-compatible
service, such as MinIO or Cloudflare R2.

<a name="laravel-cloud-buckets"></a>
### Laravel Cloud Buckets

On Laravel Cloud, `LARAVEL_CLOUD_DISK_CONFIG` adds the buckets attached
to the application, by their names.

<a name="obtaining-disk-instances"></a>
## Obtaining Disk Instances

The module's functions use the default disk. `storage.use` reaches
another by name, and `storage.from(ctx)` returns the default disk, whose
`disk(name)` reaches the others:

```v
storage.put(r, 'avatars/1.png', bytes)!
storage.use('s3').put(r, 'avatars/1.png', bytes)!
link := storage.from(r).disk('public').url(r, 'avatars/1.png')!
```

<a name="retrieving-files"></a>
## Retrieving Files

```v
contents := storage.get(r, 'file.jpg')!
if storage.exists(r, 'file.jpg')! {
	// ...
}
if storage.missing(r, 'file.jpg')! {
	// ...
}
orders := storage.json[[]Order](r, 'orders.json')!
mut stream := storage.read_stream(r, 'video.mp4')! // without holding it in memory
```

`get_with_limit` refuses a file larger than a limit.

<a name="downloading-files"></a>
### Downloading Files

```v
return web.disk_download(storage.from(r), 'invoices/1.pdf', 'Invoice.pdf')
return web.disk_file(storage.from(r), 'reports/q3.pdf') // shown in the browser
```

Both answer range requests, and send a UTF-8 file name and a sandboxing
Content-Security-Policy.

<a name="file-urls"></a>
### File URLs

```v
link := storage.use('public').url(r, 'avatars/1.png')! // https://example.com/storage/avatars/1.png
```

URLs start at `APP_URL`.

<a name="temporary-urls"></a>
### Temporary URLs

A temporary URL gives access to a private file for a while: presigned on
S3, and signed with `APP_KEY` on a local disk:

```v
download := storage.temporary_url(r, 'invoices/1.pdf', 5 * time.minute)!
```

A temporary upload URL lets a browser `PUT` a file straight to the disk:

```v
upload := storage.temporary_upload_url(r, 'incoming/video.mp4', time.hour)!
// upload.url, upload.method and upload.headers go to the browser
```

<a name="file-metadata"></a>
### File Metadata

```v
size := storage.size(r, 'file.jpg')!
modified := storage.last_modified(r, 'file.jpg')!
kind := storage.mime_type(r, 'file.jpg')!
meta := storage.stat(r, 'file.jpg')!
```

<a name="storing-files"></a>
## Storing Files

```v
storage.put(r, 'file.jpg', contents)!
mut reader := os.open('/tmp/big.csv')!
storage.write_stream(r, 'imports/big.csv', mut reader)!
```

<a name="file-uploads"></a>
### File Uploads

An upload stores itself on a disk, named 40 random characters and the
extension read from its bytes:

```v
form := r.validate[UpdateAvatar]() or { return web.fail(err) }
avatar := form.avatar or { return web.abort(422) }
path := avatar.store(r, storage.use('public'), 'avatars') or { return web.fail(err) }
named := avatar.store_as(r, storage.use('public'), 'avatars', 'user-1.png') or { return web.fail(err) }
```

<a name="copying-and-moving-files"></a>
### Copying and Moving Files

```v
storage.copy(r, 'old/file.jpg', 'new/file.jpg')!
storage.move(r, 'old/file.jpg', 'new/file.jpg')!
storage.copy_to_disk(r, 'reports/q3.pdf', storage.use('s3'), 'archive/q3.pdf')!
storage.move_to_disk(r, 'reports/q3.pdf', storage.use('s3'), 'archive/q3.pdf')!
```

<a name="deleting-files"></a>
## Deleting Files

```v
storage.delete(r, 'file.jpg')!
```

<a name="directories"></a>
## Directories

```v
files := storage.files(r, 'reports')!         // one level
everything := storage.all_files(r, 'reports')! // all levels
dirs := storage.directories(r, 'reports')!
storage.make_directory(r, 'reports/2026')!
storage.delete_directory(r, 'reports/2025')!
```

<a name="testing"></a>
## Testing

`fake_disks` swaps disks for temporary local ones, and `client.disk(name)`
asserts on them:

```v
fn test_avatars_can_be_uploaded() {
	client := laraveltest.new(bootstrap.options(), fake_disks: ['public'], refresh_database: true)
	client.upload('/avatar', {}, laraveltest.fake_image('avatar', 'avatar.png', 200, 200))
		.assert_redirect('/profile')
	client.disk('public').assert_exists('avatars/1.png')
}
```

An empty list fakes the default disk. Faked S3 disks become local disks
served at `/<name>`. `laraveltest.fake_file(field, name, kilobytes)` makes
an upload of any size.

`assert_missing` and `assert_contents` check the other cases.
