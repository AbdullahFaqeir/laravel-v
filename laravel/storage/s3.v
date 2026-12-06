module storage

import context
import encoding.xml
import io
import time
import laravel.aws
import laravel.config
import laravel.httpclient

// part_size is how much of a stream an S3 write sends at a time. A stream
// that ends sooner goes up as one upload.
const part_size = 8 << 20

// S3 keeps files in an S3-compatible bucket, through its REST API.
@[heap]
struct S3 {
	bucket   string
	endpoint string
	// endpoint_scheme, endpoint_host and endpoint_path are the endpoint's
	// parts, when it has one.
	endpoint_scheme string
	endpoint_host   string
	endpoint_path   string
	path_style      bool
	public          string
mut:
	region fn () string = unsafe { nil }
	// private is set for a private Laravel Cloud bucket, which has no
	// public URLs.
	private     bool
	credentials aws.Provider
	client      httpclient.Client
}

// new_s3 returns the disk cfg describes. A disk without a bucket, such as
// one whose variables aren't set on this machine, fails each operation
// with an error that says so. A disk without keys signs with what the
// default AWS chain finds.
fn new_s3(cfg config.S3Disk) !Driver {
	mut scheme, mut host, mut path := '', '', ''
	if cfg.endpoint != '' {
		scheme, host, path = parse_http_url(cfg.endpoint)!
		path = path.trim_right('/')
	}
	if cfg.url != '' {
		parse_http_url(cfg.url)!
	}
	if cfg.bucket == '' {
		return Driver(&Unavailable{
			reason: 'storage: the S3 disk has no bucket: set AWS_BUCKET'
		})
	}
	if cfg.endpoint != '' && !cfg.path_style && cfg.bucket.contains_any('./_') {
		return error("the bucket ${cfg.bucket} can't be part of a host name: set AWS_USE_PATH_STYLE_ENDPOINT")
	}
	return Driver(&S3{
		bucket:          cfg.bucket
		endpoint:        cfg.endpoint.trim_right('/')
		endpoint_scheme: scheme
		endpoint_host:   host
		endpoint_path:   path
		path_style:      cfg.path_style
		region:          aws.region(cfg.region, cfg.endpoint)
		public:          cfg.url.trim_right('/')
		credentials:     aws.credentials_for(cfg.credentials)
		client:          httpclient.new().timeout(0)
	})
}

fn parse_http_url(link string) !(string, string, string) {
	scheme := link.all_before('://')
	rest := if link.contains('://') { link.all_after('://') } else { '' }
	host := rest.all_before('/').all_before('?')
	path := if rest.contains('/') { '/' + rest.all_after('/').all_before('?') } else { '' }
	if host == '' || (scheme != 'http' && scheme != 'https') {
		return error("${quote(link)} isn't an HTTP or HTTPS URL")
	}
	return scheme, host, path
}

// new_cloud returns the Laravel Cloud bucket cfg describes, through its
// S3-compatible API. One without its bucket, endpoint or keys fails each
// operation with an error that says so.
fn new_cloud(cfg config.CloudDisk) !Driver {
	keys := cfg.credentials
	if cfg.bucket == '' || cfg.endpoint == '' || keys.access_key_id == ''
		|| keys.secret_access_key == '' {
		return Driver(&Unavailable{
			reason: 'storage: the Laravel Cloud disk needs its bucket, endpoint, and access key: copy them from the Laravel Cloud dashboard'
		})
	}
	mut opened := new_s3(config.S3Disk{
		bucket:      cfg.bucket
		region:      if cfg.region != '' { cfg.region } else { 'auto' }
		endpoint:    cfg.endpoint
		path_style:  true
		url:         cfg.url
		credentials: keys
	})!
	if mut opened is S3 {
		opened.private = cfg.url == ''
	}
	return opened
}

// base returns the bucket's URL for a region, its path escaped.
fn (s &S3) base(region string) string {
	if s.endpoint_host != '' && s.path_style {
		return '${s.endpoint_scheme}://${s.endpoint_host}' + aws.escape(s.endpoint_path + '/' +
			s.bucket, true)
	}
	if s.endpoint_host != '' {
		return '${s.endpoint_scheme}://${s.bucket}.${s.endpoint_host}' + aws.escape(s.endpoint_path, true)
	}
	if s.path_style {
		return 'https://s3.${region}.amazonaws.com/' + aws.escape(s.bucket, true)
	}
	return 'https://${s.bucket}.s3.${region}.amazonaws.com'
}

fn (s &S3) public_url() string {
	if s.public != '' {
		return s.public
	}
	return s.base(s.region())
}

// object returns the URL of key in the bucket, with a query in SigV4's
// order.
fn (s &S3) object(region string, key string, query httpclient.Values) string {
	mut link := s.base(region) + '/' + aws.escape(key, true)
	q := aws.canonical_query(query)
	if q != '' {
		link += '?' + q
	}
	return link
}

// S3Error is an error S3 answered with.
pub struct S3Error {
	Error
pub:
	status  int
	code    string
	message string
}

pub fn (e S3Error) msg() string {
	return 'storage: S3 answered ${e.status} ${e.code}: ${e.message}'
}

fn s3_error(status int, body []u8) S3Error {
	mut code, mut message := '', ''
	if doc := xml.XMLDocument.from_string(body.bytestr()) {
		code = aws.text_of(doc.root, 'Code')
		message = aws.text_of(doc.root, 'Message')
		if doc.root.name == 'Code' {
			code = aws.node_text(doc.root)
		}
	}
	return S3Error{
		status:  status
		code:    code
		message: if message != '' { message } else { httpclient.status_text(status) }
	}
}

// signed returns the client that sends one request, signed for region.
fn (mut s S3) signed(ctx context.Context, region string) !httpclient.Client {
	mut signer := aws.Signer{
		credentials: s.credentials
		region:      region
		service:     's3'
	}
	credentials := signer.credentials.retrieve(ctx) or { return error('storage: S3: ${err.msg()}') }
	return s.client.before_sending(fn [signer, credentials] (mut req httpclient.Request) ! {
		signer.sign_with(credentials, mut req, aws.unsigned_payload)
	})
}

// do sends a signed request about key and returns its whole answer, or an
// S3Error when S3 answers with one.
fn (mut s S3) do(ctx context.Context, method string, key string, query httpclient.Values, header map[string]string, body ?[]u8) !&httpclient.Response {
	region := s.region()
	mut client := s.signed(ctx, region)!
	client = client.headers(header)
	if b := body {
		client = client.body(b, header['Content-Type'] or { '' })
	}
	res := client.send(ctx, method, s.object(region, key, query)) or {
		return error('storage: S3: ${err.msg()}')
	}
	if res.status >= 300 {
		return s3_error(res.status, res.body)
	}
	return res
}

// stream sends a signed GET for key and returns as its headers arrive.
fn (mut s S3) stream(ctx context.Context, key string, header map[string]string) !&httpclient.Stream {
	region := s.region()
	mut client := s.signed(ctx, region)!
	mut res := client.headers(header).stream(ctx, 'GET', s.object(region, key, httpclient.Values(map[string][]string{}))) or {
		return error('storage: S3: ${err.msg()}')
	}
	if res.status >= 300 {
		body := read_all_limited(mut res.body, 64 << 10) or { []u8{} }
		res.body.close()
		return s3_error(res.status, body)
	}
	return res
}

// missing turns S3's answer for a key that isn't there into a PathError
// that is_not_exist reports.
fn missing_object(op string, key string, err IError) IError {
	if err is S3Error {
		if err.status == 404 && err.code != 'NoSuchBucket' {
			return not_exist(op, key)
		}
	}
	return err
}

fn s3_metadata(header httpclient.Header, size i64) Metadata {
	mut modified := time.Time{}
	if parsed := parse_http_date(header.get('Last-Modified')) {
		modified = parsed
	}
	return Metadata{
		size:          size
		content_type:  header.get('Content-Type')
		last_modified: modified
	}
}

fn parse_http_date(value string) ?time.Time {
	t := time.parse_rfc2822(value.replace(' GMT', ' +0000')) or { return none }
	return time.unix(t.unix())
}

fn length_of(header httpclient.Header) i64 {
	text := header.get('Content-Length')
	if text == '' {
		return -1
	}
	return text.i64()
}

fn (mut s S3) open_file(ctx context.Context, key string) !&File {
	mut res := s.stream(ctx, key, map[string]string{}) or { return missing_object('open', key, err) }
	size := length_of(res.header)
	return &File{
		Metadata: s3_metadata(res.header, size)
		path:     key
		content:  &S3Object{
			s3:      s
			ctx:     ctx
			key:     key
			etag:    res.header.get('ETag')
			size:    size
			body:    res.body
			has_body: true
		}
	}
}

// S3Object reads an object as it's read. A seek drops the response in
// progress, and the next read asks for the rest of the object from there,
// as long as it hasn't changed since it was opened.
@[heap]
struct S3Object {
	key  string
	etag string
	size i64
mut:
	s3       &S3
	ctx      context.Context
	offset   i64
	body     httpclient.Body = httpclient.Body(httpclient.text_body(''))
	has_body bool
	body_at  i64
}

fn (mut o S3Object) read(mut buf []u8) !int {
	if o.size >= 0 && o.offset >= o.size {
		return io.Eof{}
	}
	if o.has_body && o.body_at != o.offset {
		o.body.close()
		o.has_body = false
	}
	if !o.has_body {
		mut header := {
			'Range': 'bytes=${o.offset}-${o.size - 1}'
		}
		if o.etag != '' {
			header['If-Match'] = o.etag
		}
		res := o.s3.stream(o.ctx, o.key, header)!
		if res.status != 206 {
			mut body := res.body
			body.close()
			return error('storage: S3 answered a range request for ${o.key} with ${res.status}')
		}
		o.body = res.body
		o.has_body = true
		o.body_at = o.offset
	}
	n := o.body.read(mut buf) or {
		if err is io.Eof && o.size >= 0 && o.offset < o.size {
			return error('unexpected EOF')
		}
		return err
	}
	o.offset += n
	o.body_at += n
	return n
}

fn (mut o S3Object) seek(offset i64, whence int) !i64 {
	if o.size < 0 {
		return error("storage: can't seek ${o.key} without a Content-Length from S3: unsupported operation")
	}
	mut target := offset
	if whence == 1 {
		target += o.offset
	} else if whence == 2 {
		target += o.size
	}
	if target < 0 {
		return error('storage: seek before the start of the file')
	}
	o.offset = target
	return target
}

fn (mut o S3Object) close() {
	if o.has_body {
		o.body.close()
		o.has_body = false
	}
}

fn no_query() httpclient.Values {
	return httpclient.Values(map[string][]string{})
}

fn (mut s S3) stat(ctx context.Context, key string) !Metadata {
	res := s.do(ctx, 'HEAD', key, no_query(), map[string]string{}, none) or {
		return missing_object('stat', key, err)
	}
	return s3_metadata(res.header, length_of(res.header))
}

// write sends a stream that fits in one part as one upload, and a larger
// one as a multipart upload, a part at a time.
fn (mut s S3) write(ctx context.Context, key string, mut r io.Reader) ! {
	mut header := map[string]string{}
	kind := content_type(key)
	if kind != '' {
		header['Content-Type'] = kind
	}
	first := read_full(mut r, part_size)!
	if first.len < part_size {
		s.do(ctx, 'PUT', key, no_query(), header, first)!
		return
	}
	mut uploads := no_query()
	uploads['uploads'] = ['']
	res := s.do(ctx, 'POST', key, uploads, header, none)!
	doc := xml.XMLDocument.from_string(res.body.bytestr()) or {
		return error("storage: reading S3's answer: ${err.msg()}")
	}
	id := aws.text_of(doc.root, 'UploadId')
	s.upload(ctx, key, id, first, mut r) or {
		failed := err
		// The upload's parts cost money until it's aborted, even when the
		// caller has given up.
		mut abort := no_query()
		abort['uploadId'] = [id]
		s.do(context.background(), 'DELETE', key, abort, map[string]string{}, none) or {}
		return failed
	}
}

// read_full reads up to size bytes, fewer only at the end.
fn read_full(mut r io.Reader, size int) ![]u8 {
	mut out := []u8{cap: size}
	mut buf := []u8{len: 64 * 1024}
	for out.len < size {
		want := if size - out.len < buf.len { size - out.len } else { buf.len }
		mut part := unsafe { buf[..want] }
		n := read_some(mut r, mut part)!
		if n < 0 {
			break
		}
		out << part[..n]
	}
	return out
}

// upload sends the parts of a multipart upload, starting with first, and
// completes it.
fn (mut s S3) upload(ctx context.Context, key string, id string, first []u8, mut r io.Reader) ! {
	mut parts := []string{}
	mut part := first.clone()
	for number := 1; true; number++ {
		if number > 10000 {
			return error('storage: S3 takes at most 10,000 parts of 8 MiB in one upload')
		}
		mut query := no_query()
		query['partNumber'] = [number.str()]
		query['uploadId'] = [id]
		answer := s.do(ctx, 'PUT', key, query, map[string]string{}, part)!
		parts << '<Part><PartNumber>${number}</PartNumber><ETag>${xml_escape(answer.header.get('ETag'))}</ETag></Part>'
		part = read_full(mut r, part_size)!
		if part.len == 0 {
			break
		}
	}
	body := '<CompleteMultipartUpload>' + parts.join('') + '</CompleteMultipartUpload>'
	mut query := no_query()
	query['uploadId'] = [id]
	res := s.do(ctx, 'POST', key, query, map[string]string{}, body.bytes())!
	decode_result(res, 'CompleteMultipartUpload', "S3 couldn't complete the upload")!
}

fn xml_escape(s string) string {
	return s.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;').replace('"',
		'&quot;')
}

// decode_result reads the answer to a copy or a multipart completion,
// which S3 may answer with a 200 and an error in the body.
fn decode_result(res &httpclient.Response, op string, message string) ! {
	doc := xml.XMLDocument.from_string(res.body.bytestr()) or {
		return error("storage: reading S3's answer: ${err.msg()}")
	}
	if doc.root.name == 'Error' {
		return S3Error{
			status:  200
			code:    op
			message: message
		}
	}
}

fn (mut s S3) delete(ctx context.Context, key string) ! {
	s.do(ctx, 'DELETE', key, no_query(), map[string]string{}, none) or {
		if is_not_exist(missing_object('delete', key, err)) {
			return
		}
		return err
	}
}

// copy_from copies key from source to destination inside S3, without the
// bytes passing through the application. It returns false when S3 can't,
// such as across regions or for an object over 5 GiB, so the caller
// streams the file.
fn (mut s S3) copy_from(ctx context.Context, mut source S3, key string, destination string) !bool {
	if s.endpoint != source.endpoint || s.region() != source.region() {
		return false
	}
	metadata := source.stat(ctx, key)!
	if metadata.size > i64(5) << 30 {
		return false
	}
	res := s.do(ctx, 'PUT', destination, no_query(), {
		'X-Amz-Copy-Source': '/' + source.bucket + '/' + aws.escape(key, true)
	}, none) or {
		if err is S3Error {
			if err.code in ['AccessDenied', 'NotImplemented'] {
				return false
			}
		}
		return err
	}
	decode_result(res, 'CopyObject', "S3 couldn't copy " + key)!
	return true
}

fn (mut s S3) list(ctx context.Context, directory string, recursive bool, directories bool) ![]string {
	prefix := if directory != '' { directory + '/' } else { '' }
	return s.list_prefix(ctx, prefix, recursive, directories)
}

fn (mut s S3) list_prefix(ctx context.Context, prefix string, recursive bool, directories bool) ![]string {
	mut query := no_query()
	query['prefix'] = [prefix]
	if !recursive || directories {
		query['delimiter'] = ['/']
	}
	mut out := []string{}
	for page in s.pages(ctx, query)! {
		if directories {
			for common in page.prefixes {
				out << common.trim_right('/')
				if recursive {
					out << s.list_prefix(ctx, common, true, true)!
				}
			}
		} else {
			for key in page.keys {
				if !key.ends_with('/') {
					out << key
				}
			}
		}
	}
	return out
}

struct Listing {
	keys      []string
	prefixes  []string
	truncated bool
	next      string
}

// pages lists the objects query asks for, up to 1,000 a page.
fn (mut s S3) pages(ctx context.Context, query_in httpclient.Values) ![]Listing {
	mut query := httpclient.Values(map[string][]string(query_in).clone())
	query['list-type'] = ['2']
	query['max-keys'] = ['1000']
	mut out := []Listing{}
	for {
		page := s.list_page(ctx, query)!
		out << page
		if !page.truncated || page.next == '' {
			break
		}
		query['continuation-token'] = [page.next]
	}
	return out
}

fn (mut s S3) list_page(ctx context.Context, query httpclient.Values) !Listing {
	res := s.do(ctx, 'GET', '', query, map[string]string{}, none)!
	doc := xml.XMLDocument.from_string(res.body.bytestr()) or {
		return error("storage: reading S3's answer: ${err.msg()}")
	}
	mut keys := []string{}
	for node in doc.root.get_elements_by_tag('Contents') {
		keys << aws.text_of(node, 'Key')
	}
	mut prefixes := []string{}
	for node in doc.root.get_elements_by_tag('CommonPrefixes') {
		prefixes << aws.text_of(node, 'Prefix')
	}
	mut truncated, mut next := false, ''
	for child in doc.root.children {
		if child is xml.XMLNode {
			if child.name == 'IsTruncated' {
				truncated = aws.node_text(child) == 'true'
			} else if child.name == 'NextContinuationToken' {
				next = aws.node_text(child)
			}
		}
	}
	return Listing{
		keys:      keys
		prefixes:  prefixes
		truncated: truncated
		next:      next
	}
}

fn (mut s S3) make_directory(ctx context.Context, key string) ! {
	s.do(ctx, 'PUT', key + '/', no_query(), map[string]string{}, []u8{})!
}

fn (mut s S3) directory_exists(ctx context.Context, key string) !bool {
	mut query := no_query()
	query['list-type'] = ['2']
	query['prefix'] = [key + '/']
	query['max-keys'] = ['1']
	page := s.list_page(ctx, query)!
	return page.keys.len > 0
}

fn (mut s S3) delete_directory(ctx context.Context, key string) ! {
	mut query := no_query()
	query['prefix'] = [key + '/']
	for page in s.pages(ctx, query)! {
		for object in page.keys {
			s.delete(ctx, object)!
		}
	}
}

// presign returns a URL that sends method to key until lifetime has
// passed. S3 takes lifetimes of a second to a week.
fn (mut s S3) presign(ctx context.Context, method string, key string, lifetime time.Duration) !SignedRequest {
	if lifetime < time.second || lifetime > 7 * 24 * time.hour {
		return error('storage: S3 signs URLs for a second to a week, not ${lifetime}')
	}
	region := s.region()
	mut signer := aws.Signer{
		credentials: s.credentials
		region:      region
		service:     's3'
	}
	link := signer.presign(ctx, method, s.object(region, key, no_query()), lifetime) or {
		return error('storage: S3: ${err.msg()}')
	}
	return SignedRequest{
		url:    link
		method: method
	}
}
