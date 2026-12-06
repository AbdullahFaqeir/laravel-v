module config

import json2

// Filesystems are the application's storage disks by name, and the
// default one.
pub struct Filesystems {
pub mut:
	// default names the disk storage.from returns, from FILESYSTEM_DISK.
	default string = 'local'
	// disks are the disks by name. from_env defines local and public,
	// adds s3 when AWS_BUCKET is set, and on Laravel Cloud a disk for
	// each bucket the environment has. Add more as entries:
	//
	//	cfg.filesystems.disks['documents'] = config.LocalDisk{root: 'storage/app/documents'}
	disks map[string]Disk
}

// Disk is where a disk keeps its files: a LocalDisk, S3Disk, CloudDisk or
// ReadThroughDisk.
pub type Disk = CloudDisk | LocalDisk | ReadThroughDisk | S3Disk

// LocalDisk keeps files in a directory. Paths can't leave its root.
pub struct LocalDisk {
pub:
	// root is the directory, relative to the application's base path
	// unless it's absolute.
	root string
	// mount is the URL path that serves the disk's files, such as
	// /storage; empty serves none. Unless the disk is public, only
	// signed temporary URLs reach them.
	mount string
	// public lets anyone download from mount, and gives the disk public
	// URLs.
	public bool
}

// S3Disk keeps files in an Amazon S3 bucket, or an S3-compatible service
// such as Cloudflare R2 or MinIO.
pub struct S3Disk {
pub:
	// bucket is the bucket's name, from AWS_BUCKET.
	bucket string
	// region is the bucket's region, from AWS_DEFAULT_REGION. Empty asks
	// AWS_REGION, the AWS profile or the EC2 instance metadata, and is
	// us-east-1 without one; a disk with an endpoint never asks the
	// metadata service.
	region string
	// endpoint is an S3-compatible service's URL, from AWS_ENDPOINT;
	// empty is Amazon S3.
	endpoint string
	// path_style puts the bucket in the URL's path in place of its host,
	// from AWS_USE_PATH_STYLE_ENDPOINT, as MinIO needs.
	path_style bool
	// url is the base of public links, such as a CDN, from AWS_URL;
	// empty builds them from the bucket.
	url string
	// credentials are keys to sign with. Without an access key ID and a
	// secret, the disk finds credentials as the AWS SDKs do: the
	// environment, the shared config and credentials files (roles, SSO
	// and credential_process too), a web identity token, the ECS
	// container endpoint and the EC2 instance metadata.
	credentials AWSCredentials
}

// AWSCredentials are the keys that sign requests to AWS services such as
// S3, SQS and SES.
pub struct AWSCredentials {
pub:
	// access_key_id is from AWS_ACCESS_KEY_ID.
	access_key_id string
	// secret_access_key is from AWS_SECRET_ACCESS_KEY.
	secret_access_key string
	// session_token comes with temporary keys, from AWS_SESSION_TOKEN.
	session_token string
}

fn aws_credentials_from_env(env &Env) AWSCredentials {
	return AWSCredentials{
		access_key_id:     env.string('AWS_ACCESS_KEY_ID', '')
		secret_access_key: env.string('AWS_SECRET_ACCESS_KEY', '')
		session_token:     env.string('AWS_SESSION_TOKEN', '')
	}
}

// CloudDisk keeps files in a Laravel Cloud object storage bucket. On
// Laravel Cloud, from_env adds one for each bucket the environment has, by
// the name the dashboard gives it, so make one yourself only to reach a
// bucket from elsewhere. Requests use path-style URLs and leave objects'
// ACLs alone, since the bucket's visibility covers every file.
pub struct CloudDisk {
pub:
	bucket string
	// endpoint is the bucket's S3-compatible URL without the bucket, such
	// as https://<account>.r2.cloudflarestorage.com.
	endpoint string
	// region signs the requests; empty is auto.
	region      string
	credentials AWSCredentials
	// url is a public bucket's base URL, such as
	// https://avatars.laravel.cloud; empty is a private bucket, whose
	// files only temporary URLs reach.
	url string
}

// ReadThroughDisk reads from a fallback disk while files move to a primary
// one: reads try primary first, writes go to primary, and deletes remove
// from both.
pub struct ReadThroughDisk {
pub:
	primary  string
	fallback string
	// promotion says whether a file read from the fallback is copied to
	// the primary.
	promotion Promotion
}

// Promotion is whether a ReadThroughDisk copies a file it read from its
// fallback onto its primary.
pub enum Promotion {
	// best_effort copies it, and reports a failed copy while the read
	// still succeeds. It's the default.
	best_effort
	// required copies it, and fails the read when the copy fails.
	required
	// never leaves it on the fallback.
	never
}

fn filesystems_from_env(mut env Env) Filesystems {
	mut disks := map[string]Disk{}
	disks['local'] = LocalDisk{
		root:  'storage/app/private'
		mount: '/storage/private/local'
	}
	disks['public'] = LocalDisk{
		root:   'storage/app/public'
		mount:  '/storage'
		public: true
	}
	bucket := env.string('AWS_BUCKET', '')
	if bucket != '' {
		disks['s3'] = S3Disk{
			bucket:      bucket
			region:      env.string('AWS_DEFAULT_REGION', '')
			endpoint:    env.string('AWS_ENDPOINT', '')
			path_style:  env.bool('AWS_USE_PATH_STYLE_ENDPOINT', false)
			url:         env.string('AWS_URL', '')
			credentials: aws_credentials_from_env(env)
		}
	}
	mut filesystems := Filesystems{
		default: env.string('FILESYSTEM_DISK', 'local')
		disks:   disks
	}
	described := env.string('LARAVEL_CLOUD_DISK_CONFIG', '')
	if described != '' {
		// The description holds credentials, so the problem doesn't quote
		// it.
		buckets := cloud_disks_from_json(described) or {
			env.record('LARAVEL_CLOUD_DISK_CONFIG', "config: LARAVEL_CLOUD_DISK_CONFIG isn't Laravel Cloud's JSON description of the environment's buckets")
			[]CloudBucket{}
		}
		for b in buckets {
			if b.is_default {
				filesystems.default = b.disk
			}
			filesystems.disks[b.disk] = CloudDisk{
				bucket:      b.bucket
				endpoint:    b.endpoint
				region:      b.region
				credentials: AWSCredentials{
					access_key_id:     b.access_key_id
					secret_access_key: b.access_key_secret
				}
				url:         b.url
			}
		}
	}
	return filesystems
}

// CloudBucket is one bucket in LARAVEL_CLOUD_DISK_CONFIG.
struct CloudBucket {
	disk              string
	bucket            string
	endpoint          string
	region            string
	access_key_id     string
	access_key_secret string
	url               string
	is_default        bool
}

// cloud_disks_from_json reads Laravel Cloud's description of the buckets
// an environment has. One that's missing a bucket's name, endpoint or keys
// adds no disks.
fn cloud_disks_from_json(described string) ![]CloudBucket {
	buckets := json2.decode[[]CloudBucket](described)!
	for b in buckets {
		if b.disk == '' || b.bucket == '' || b.endpoint == '' || b.access_key_id == ''
			|| b.access_key_secret == '' {
			return error('a bucket is missing its disk, bucket, endpoint, or keys')
		}
	}
	return buckets
}
