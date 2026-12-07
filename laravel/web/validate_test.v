module web

import context
import os
import time
import laravel.date as civil
import laravel.numeric as num
import laravel.validation
import laravel.validation.rule

// Ported from the Go port's web/validate_test.go.

fn send(h Handler, method string, target string, content_type string, body string) Response {
	mut r := new_request(method, target)
	r.header.add_custom('Accept', 'application/json') or { panic(err) }
	if content_type != '' {
		r.header.add_custom('Content-Type', content_type) or { panic(err) }
	}
	r.body = body
	res := respond(h, mut r)
	r.finish()
	return res
}

fn post_json(h Handler, target string, body string) Response {
	return send(h, 'POST', target, 'application/json', body)
}

fn get_query(h Handler, target string) Response {
	return send(h, 'GET', target, '', '')
}

// json_path reads the response's JSON at a dot path, as webtest's
// AssertJSONPath does.
fn json_path(res Response, path string) string {
	data := validation.decode_json(res.body) or { panic('not JSON: ${res.body}') }
	mut node := data
	if path != '' {
		for key in path.split('.') {
			found, ok := validation.child_of(node, key)
			if !ok {
				return '<missing>'
			}
			node = found
		}
	}
	return validation.to_json(node)
}

// norm writes JSON text as json_path does, so objects compare whatever
// the order of their keys, as webtest's assertions do.
fn norm(text string) string {
	return validation.to_json(validation.decode_json(text) or { panic('bad JSON: ${text}') })
}

fn assert_invalid(res Response, fields ...string) {
	assert res.status == 422, res.body
	for f in fields {
		data := validation.decode_json(res.body) or { panic(err) }
		errors, _ := validation.child_of(data, 'errors')
		_, ok := validation.child_of(errors, f)
		assert ok, '${f} not invalid in ${res.body}'
	}
}

fn validate_handler[T]() Handler {
	return fn [T] (mut r Request) Response {
		r.validate[T]() or { return fail(err) }
		return no_content()
	}
}

struct UpdateProfile {
	name     string
	age      int
	nickname string
}

fn (f &UpdateProfile) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.name, rule.required.message('Who are you?')),
		rule.field(&f.age).label('your age').invalid(':Attribute is a whole number.'),
		rule.field(&f.nickname, rule.max(10), rule.alpha).label('nick'))
}

fn test_validate_uses_the_forms_rules_labels_and_messages() {
	res := post_json(validate_handler[UpdateProfile](), '/', '{"age": "old", "nickname": "taylor_otwell"}')
	assert res.status == 422
	assert json_path(res, 'message') == norm('"Who are you? (and 3 more errors)"')
	assert json_path(res, 'errors.age') == norm('["Your age is a whole number."]')
	assert json_path(res, 'errors.nickname') == norm('["The nick field must not be greater than 10 characters.","The nick field must only contain letters."]')
}

struct StoreMonitor {
	kind   string
	target string
	limit  int @[json: '-']
}

fn (form &StoreMonitor) request_rules(mut r Request) !validation.Rules {
	if 'flags-down' in r.query.to_map() {
		return error("the feature flags can't be read")
	}
	return validation.rules_for(form, rule.field(&form.kind, rule.one_of('http', 'ping')),
		rule.field(&form.target, rule.required, rule.max(form.limit), rule.when(form.kind == 'http',
		rule.url)))
}

fn test_rules_from_the_request_see_the_bound_input_and_the_handlers_fields() {
	h := fn (mut r Request) Response {
		mut form := StoreMonitor{
			limit: 20
		}
		r.validate_into(mut form) or { return fail(err) }
		return no_content()
	}
	mut res := post_json(h, '/', '{"kind": "http", "target": "example.com"}')
	assert res.status == 422
	assert json_path(res, 'errors.target') == norm('["The target field must be a valid URL."]')
	assert post_json(h, '/', '{"kind": "ping", "target": "example.com"}').status == 204
	res = post_json(h, '/', '{"kind": "ping", "target": "status.example.com.internal"}')
	assert res.status == 422
	assert json_path(res, 'errors.target') == norm('["The target field must not be greater than 20 characters."]')
	assert post_json(h, '/?flags-down', '{"kind": "ping", "target": "example.com"}').status == 500
}

struct ShippingAddress {
	country string @[json: 'countryCode']
}

struct CheckoutConfirmation {
	shipping ShippingAddress @[json: 'shippingAddress']
	country  string          @[json: 'confirmedCountry']
}

fn (f &CheckoutConfirmation) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.shipping.country).label('shipping country'),
		rule.field(&f.country, rule.same(&f.shipping.country).message('Choose the same country as :other.')))
}

fn test_validate_compares_the_bound_nested_field() {
	h := validate_handler[CheckoutConfirmation]()
	res := post_json(h, '/', '{"shippingAddress": {"countryCode": "CA"}, "confirmedCountry": "US"}')
	assert res.status == 422
	assert json_path(res, 'errors.confirmedCountry') == norm('["Choose the same country as shipping country."]')
	assert post_json(h, '/', '{"shippingAddress": {"countryCode": "CA"}, "confirmedCountry": "CA"}').status == 204
}

struct StoreOrderItem {
	quantity u32
}

fn (i &StoreOrderItem) rules() validation.Rules {
	return validation.rules_for(i, rule.field(&i.quantity, rule.min(1)).label('quantity of item #:position').invalid('Item #:position needs a whole number.'))
}

struct StoreOrder {
	items []StoreOrderItem
}

fn test_a_value_of_the_wrong_type_fails_as_a_rule_with_the_forms_messages() {
	res := post_json(validate_handler[StoreOrder](), '/', '{"items": [{"quantity": 2}, {"quantity": "two"}, {"quantity": 0}]}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"items.1.quantity":["Item #2 needs a whole number."],"items.2.quantity":["The quantity of item #3 field must be at least 1."]}')
}

struct SignUp {
	name     string
	email    string
	password string
	terms    bool
}

fn (f &SignUp) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.name, rule.required), rule.field(&f.email,
		rule.required), rule.field(&f.password, rule.required), rule.field(&f.terms, rule.accepted))
}

fn test_the_json_errors_follow_the_forms_fields() {
	for _ in 0 .. 5 {
		res := post_json(validate_handler[SignUp](), '/', '{}')
		assert res.status == 422
		mut at := -1
		for f in ['name', 'email', 'password', 'terms'] {
			next := res.body.index('"${f}":') or { -1 }
			assert next >= at, res.body
			at = next
		}
	}
}

struct BigOrder {
	id       i64
	quantity f64
	ref      string
}

fn (f &BigOrder) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.id, rule.required, rule.integer, rule.min(1)),
		rule.field(&f.quantity, rule.numeric), rule.field(&f.ref, rule.one_of('9007199254740993')))
}

fn test_validate_keeps_a_json_integer_past_2_to_53_exact() {
	h := fn (mut r Request) Response {
		order := r.validate[BigOrder]() or { return fail(err) }
		return Response{
			body: '{"id":${order.id},"quantity":${validation.format_json_float(order.quantity,
				64)}}'
		}
	}
	res := post_json(h, '/', '{"id": 9007199254740993, "quantity": 9007199254740993, "ref": "9007199254740993"}')
	assert res.status == 200, res.body
	assert res.body == '{"id":9007199254740993,"quantity":9007199254740992}'
}

struct TestFile {
	field   string
	name    string
	content string
}

// upload sends a multipart form with text fields and files.
fn upload(h Handler, target string, fields [][]string, files []TestFile) Response {
	boundary := 'TestBoundary7MA4YWxkTrZu0gW'
	mut body := ''
	for f in fields {
		body += '--${boundary}\r\nContent-Disposition: form-data; name="${f[0]}"\r\n\r\n${f[1]}\r\n'
	}
	for f in files {
		body += '--${boundary}\r\nContent-Disposition: form-data; name="${f.field}"; filename="${f.name}"\r\nContent-Type: application/octet-stream\r\n\r\n${f.content}\r\n'
	}
	body += '--${boundary}--\r\n'
	return send(h, 'POST', target, 'multipart/form-data; boundary=${boundary}', body)
}

fn post_form(h Handler, target string, body string) Response {
	return send(h, 'POST', target, 'application/x-www-form-urlencoded', body)
}

struct Paging {
	page     string
	per_page int
}

struct SearchPosts {
	Paging
	page int
}

fn (f &SearchPosts) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.page, rule.max(100)), rule.field(&f.per_page,
		rule.max(50)))
}

fn test_a_field_hides_an_embedded_field_of_the_same_name() {
	h := fn (mut r Request) Response {
		mut form := SearchPosts{}
		if 'query' in r.query.to_map() {
			form = r.query[SearchPosts]() or { return fail(err) }
		} else {
			form = r.validate[SearchPosts]() or { return fail(err) }
		}
		return Response{
			body: '{"embedded_page":${validation.to_json(form.Paging.page)},"page":${form.page},"per_page":${form.per_page}}'
		}
	}
	// The form's own page hides the embedded one, as in encoding/json.
	mut res := post_form(h, '/', 'page=500&per_page=60')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"page":["The page field must not be greater than 100."],"per_page":["The per page field must not be greater than 50."]}')
	res = post_form(h, '/', 'page=7&per_page=20')
	assert res.status == 200
	assert res.body == '{"embedded_page":"","page":7,"per_page":20}'
	res = get_query(h, '/?query=1&page=500&per_page=20')
	assert res.status == 200, res.body
	assert res.body == '{"embedded_page":"","page":0,"per_page":20}'
}

struct EditProfileAddress {
	city string
}

fn (a &EditProfileAddress) rules() validation.Rules {
	return validation.rules_for(a, rule.field(&a.city, rule.required))
}

struct EditProfile {
	name    validation.Sometimes[string]
	bio     validation.Sometimes[?string]
	age     validation.Sometimes[int]
	address validation.Sometimes[EditProfileAddress]
}

fn (f &EditProfile) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.name, rule.required, rule.max(5)), rule.field(&f.bio,
		rule.max(10)), rule.field(&f.age, rule.max(120)))
}

fn edit_profile_json(f EditProfile) string {
	mut parts := []string{}
	if f.name.present {
		parts << '"name":${validation.to_json(f.name.value)}'
	}
	if f.bio.present {
		parts << '"bio":' + if bio := f.bio.value { validation.to_json(bio) } else { 'null' }
	}
	if f.age.present {
		parts << '"age":${f.age.value}'
	}
	return '{' + parts.join(',') + '}'
}

fn test_sometimes_skips_the_rules_of_a_field_the_request_leaves_out() {
	h := fn (mut r Request) Response {
		form := r.validate[EditProfile]() or { return fail(err) }
		return Response{
			body: edit_profile_json(form)
		}
	}
	mut res := send(h, 'PATCH', '/', 'application/json', '{}')
	assert res.status == 200
	assert res.body == '{}'
	res = send(h, 'PATCH', '/', 'application/json', '{"name": "Tay", "bio": null}')
	assert res.status == 200
	assert res.body == '{"name":"Tay","bio":null}'
	res = send(h, 'PATCH', '/', 'application/json', '{"name": null, "address": {}}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"name":["The name field is required."],"address.city":["The address.city field is required."]}')
	// A form sends the age as text, which the rules measure as the number
	// the field holds.
	res = send(h, 'PATCH', '/', 'application/x-www-form-urlencoded', 'age=150')
	assert res.status == 422
	assert json_path(res, 'errors.age') == norm('["The age field must not be greater than 120."]')
	res = send(h, 'PATCH', '/', 'application/x-www-form-urlencoded', 'age=old')
	assert json_path(res, 'errors.age') == norm('["The age field must be an integer."]')
	// An int can't hold null, and rules skip null, so a null age would
	// write a 0 that max never checked.
	res = send(h, 'PATCH', '/', 'application/json', '{"age": null}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"age":["The age field is required."]}')
}

struct IssueFilters {
	priority string
	page     int
	assignee i64
	search   validation.Sometimes[string] @[json: 'q']
	labels   []i64
}

fn (f &IssueFilters) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.priority, rule.one_of('low', 'high')),
		rule.field(&f.page, rule.min(1)), rule.field(&f.search, rule.max(5)))
}

fn issue_filters_json(f IssueFilters) string {
	mut out := '{"assignee":${f.assignee},"labels":[${f.labels.map(it.str()).join(',')}],"page":${f.page},"priority":${validation.to_json(f.priority)}'
	if f.search.present {
		out += ',"q":${validation.to_json(f.search.value)}'
	}
	return out + '}'
}

fn test_query_drops_optional_invalid_fields_and_keeps_defaults() {
	h := through(fn (mut r Request) Response {
		mut filters := IssueFilters{
			page: 1
		}
		r.query_into(mut filters) or { return fail(err) }
		return Response{
			body: issue_filters_json(filters)
		}
	}, [Middleware(TrimStringsForTest{}), ConvertEmptyStringsForTest{}])
	cases := [
		['/?priority=bogus&page=0&assignee=7&q=bookmarked&labels[]=1&labels[]=urgent',
			'{"assignee":7,"labels":[],"page":1,"priority":""}'],
		['/?priority=high&page=abc&assignee=me&q=bug&labels[]=1&labels[]=2',
			'{"assignee":0,"labels":[1,2],"page":1,"priority":"high","q":"bug"}'],
		['/?page=', '{"assignee":0,"labels":[],"page":1,"priority":""}'],
		['/?page=3', '{"assignee":0,"labels":[],"page":3,"priority":""}'],
	]
	for c in cases {
		res := get_query(h, c[0])
		assert res.status == 200, '${c[0]}: ${res.body}'
		assert res.body == c[1], c[0]
	}
	// Query ignores the body.
	res := post_json(h, '/?priority=high', '{"priority": "low", "page": 9, "assignee": 42}')
	assert res.status == 200
	assert res.body == '{"assignee":0,"labels":[],"page":1,"priority":"high"}'
}

// The web module can't import the middleware module, which imports it, so
// these are the same transforms as middleware.TrimStrings and
// ConvertEmptyStrings.
struct TrimStringsForTest {}

fn (m TrimStringsForTest) handle(mut r Request, next Next) Response {
	r.transform(fn (key string, value validation.Value) validation.Value {
		if value !is string || key.all_after_last('.') in ['password', 'password_confirmation',
			'current_password'] {
			return value
		}
		return validation.Value(validation.trim_space(value as string))
	})
	return next(mut r)
}

struct ConvertEmptyStringsForTest {}

fn (m ConvertEmptyStringsForTest) handle(mut r Request, next Next) Response {
	r.transform(fn (key string, value validation.Value) validation.Value {
		if value is string && value == '' {
			return validation.null
		}
		return value
	})
	return next(mut r)
}

struct OauthCallback {
	code  string
	state string
	page  int
}

fn (f &OauthCallback) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.code, rule.required, rule.max(10)), rule.field(&f.state,
		rule.required), rule.field(&f.page, rule.min(1)))
}

fn test_query_fails_with_400_on_required_fields() {
	h := through(fn (mut r Request) Response {
		mut params := OauthCallback{
			page: 1
		}
		r.query_into(mut params) or { return fail(err) }
		return Response{
			body: '{"code":${validation.to_json(params.code)},"page":${params.page},"state":${validation.to_json(params.state)}}'
		}
	}, [Middleware(TrimStringsForTest{}), ConvertEmptyStringsForTest{}])
	mut res := get_query(h, '/?page=bad')
	assert res.status == 400
	assert json_path(res, 'errors') == norm('{"code":["The code field is required."],"state":["The state field is required."]}')
	// A rule failure on a required parameter keeps its own message.
	res = get_query(h, '/?code=waytoolongcode&state=ok&page=0')
	assert res.status == 400
	assert json_path(res, 'errors') == norm('{"code":["The code field must not be greater than 10 characters."]}')
	// A browser gets a 400 page.
	mut r := new_request('GET', '/?state=ok')
	page := respond(h, mut r)
	assert page.status == 400
	assert page.body.contains('Bad Request')
	res = get_query(h, '/?code=abc123&state=xyz&page=0')
	assert res.status == 200
	assert res.body == '{"code":"abc123","page":1,"state":"xyz"}'
}

fn test_invalid_answers_as_a_failed_validation() {
	res := post_json(fn (mut r Request) Response {
		return invalid('starts_on', "The arrival date can't be in the past.")
	}, '/', '{"starts_on": "2020-01-01"}')
	assert res.status == 422
	assert res.body == '{"errors":{"starts_on":["The arrival date can\'t be in the past."]},"message":"The arrival date can\'t be in the past."}'
}

struct TicketReply {
	body  string
	files []&Upload
}

struct NewTicket {
	attachments []&Upload
	replies     []TicketReply
}

fn (f &NewTicket) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.attachments, rule.max(2), rule.each(rule.file)))
}

fn test_files_with_indexed_keys_bind_in_index_order() {
	h := fn (mut r Request) Response {
		form := r.validate[NewTicket]() or { return fail(err) }
		mut names := []string{}
		for u in form.attachments {
			names << u.name()
		}
		for reply in form.replies {
			for u in reply.files {
				names << u.name()
			}
		}
		return text(names.join(' '))
	}
	// Inertia sends a list of files with indexed keys.
	mut res := upload(h, '/', [['replies[0][body]', "Here's the log."]], [
		TestFile{'attachments[1]', 'b.txt', 'b'},
		TestFile{'attachments[0]', 'a.txt', 'a'},
		TestFile{'replies[0][files][0]', 'c.txt', 'c'},
	])
	assert res.status == 200, res.body
	assert res.body == 'a.txt b.txt c.txt'
	// A list whose items hold only files gets an item for each index.
	res = upload(h, '/', [][]string{}, [TestFile{'replies[1][files][0]', 'd.txt', 'd'},
		TestFile{'replies[0][files][0]', 'c.txt', 'c'}, TestFile{'replies[1][files][1]', 'e.txt', 'e'}])
	assert res.status == 200, res.body
	assert res.body == 'c.txt d.txt e.txt'
	// The list's rules see every file.
	res = upload(h, '/', [][]string{}, [TestFile{'attachments[0]', 'a.txt', 'a'},
		TestFile{'attachments[1]', 'b.txt', 'b'}, TestFile{'attachments[2]', 'c.txt', 'c'}])
	assert res.status == 422
	assert json_path(res, 'message') == norm('"The attachments field must not have more than 2 items."')
}

struct Attachment {
	file ?&Upload
}

struct MixedReply {
	body        string
	files       []&Upload
	attachments []Attachment
}

struct MixedPayload {
	replies []MixedReply
}

fn test_bind_keeps_file_only_items_in_mixed_lists() {
	h := fn (mut r Request) Response {
		form := r.bind[MixedPayload]() or { return fail(err) }
		mut parts := []string{}
		for i, reply in form.replies {
			mut names := []string{}
			for f in reply.files {
				names << f.name()
			}
			for a in reply.attachments {
				if f := a.file {
					names << 'att:' + f.name()
				}
			}
			parts << '${i}:${reply.body}[${names.join(',')}]'
		}
		return text(parts.join(' '))
	}
	// Text on index 0 makes replies a list; index 1 has only files.
	mut res := upload(h, '/', [['replies[0][body]', 'text']], [
		TestFile{'replies[1][files][0]', 'd.txt', 'd'},
		TestFile{'replies[1][files][1]', 'e.txt', 'e'},
	])
	assert res.status == 200, res.body
	assert res.body == '0:text[] 1:[d.txt,e.txt]'
	// A sparse index past the list and a list of files in index 0.
	res = upload(h, '/', [['replies[0][body]', 'first']], [
		TestFile{'replies[0][attachments][0][file]', 'a.txt', 'a'},
		TestFile{'replies[2][files][0]', 'sparse.txt', 's'},
	])
	assert res.status == 200, res.body
	assert res.body == '0:first[att:a.txt] 1:[sparse.txt]'
	// A scalar at replies still fails as a list mismatch.
	res = upload(h, '/', [['replies', 'not-a-list']], [
		TestFile{'replies[1][files][0]', 'd.txt', 'd'},
	])
	assert res.status == 422
	assert json_path(res, 'errors.replies.0') == norm('"The replies field must be a list."')
}

struct SignUpReply {
	body string
}

fn (r &SignUpReply) rules() validation.Rules {
	return validation.rules_for(r, rule.field(&r.body, rule.max(5)))
}

struct SignUpWithUploads {
	username string
	tags     []string
	replies  []SignUpReply
	photos   []&Upload
}

fn (f &SignUpWithUploads) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.username, rule.not_one_of('admin')), rule.field(&f.tags,
		rule.each(rule.not_one_of('admin'))), rule.field(&f.photos, rule.each(rule.image)))
}

fn test_an_upload_shares_its_path_with_no_other_input() {
	gif := 'GIF89a\x01\x00\x01\x00\x00\x00\x00;'
	script := "<?php system(\$_GET['c']);"
	h := validate_handler[SignUpWithUploads]()
	// Validation reads only the body, so a query parameter named avatar
	// can't collide with an avatar upload, while a text field inside the
	// same multipart body still fails.
	mut res := upload(avatar_handler(), '/?avatar=evil', [][]string{}, [
		TestFile{'avatar', 'small.png', 'x'},
	])
	assert res.status == 200, res.body
	assert res.body == 'small.png'
	res = upload(avatar_handler(), '/', [['avatar', 'evil']], [
		TestFile{'avatar', 'small.png', 'x'},
	])
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"avatar":["The avatar field must be a file."]}')
	// Validation sees the uploads where text and uploads meet, so binding
	// the text would hand the handler a value no rule checked.
	res = upload(h, '/', [['username', 'admin']], [TestFile{'username', 'a.gif', gif}])
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"username":["The username field must be a string."]}')
	res = upload(h, '/?username=admin', [][]string{}, [TestFile{'username', 'a.gif', gif}])
	assert_invalid(res, 'username')
	res = upload(h, '/', [['username', 'admin']], [TestFile{'username[x]', 'a.gif', gif}])
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"username":["The username field must be a string."]}')
	res = upload(h, '/', [['tags[0]', 'admin']], [TestFile{'tags[0][x]', 'a.gif', gif}])
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"tags.0":["The tags.0 field must be a string."]}')
	res = upload(h, '/', [['replies[0][body]', 'far too long']], [
		TestFile{'replies[0]', 'a.gif', gif},
	])
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"replies":["The replies field must be a list."]}')
	// Uploads beneath another upload's path would replace it where
	// validation looks, while photos still binds the script.
	for field in ['photos', 'photos[]'] {
		res = upload(h, '/', [][]string{}, [TestFile{field, 'shell.php', script},
			TestFile{'photos[0]', 'a.gif', gif}, TestFile{'photos[2]', 'b.gif', gif}])
		assert res.status == 422, field
		assert json_path(res, 'errors.photos') == norm('["The photos field must be a file."]')
	}
	// The photos are read from their bytes: a GIF passes, and a script
	// named as a GIF doesn't.
	res = upload(h, '/', [][]string{}, [TestFile{'photos[0]', 'a.gif', gif}])
	assert res.status == 204, res.body
	res = upload(h, '/', [][]string{}, [TestFile{'photos[0]', 'a.gif', script}])
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"photos.0":["The photos.0 field must be an image."]}')
}

struct AvatarForm {
	title  string
	avatar ?&Upload
	photos []&Upload
}

struct KeptPath {
mut:
	path string
}

fn test_uploads_are_sniffed_and_removed_after_the_response() {
	png := '\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89'
	mut kept := &KeptPath{}
	h := fn [mut kept, png] (mut r Request) Response {
		mut form := AvatarForm{}
		r.bind_into(mut form) or { return fail(err) }
		avatar := form.avatar or { return text('no avatar') }
		kept.path = avatar.path
		content := os.read_file(avatar.path) or { return fail(err) }
		return text('${form.title}|${form.photos.len}|${avatar.name()}|${avatar.size()}|${avatar.content_type()}|${avatar.extension()}|${content == png}')
	}
	// The client claims a text file with a path for a name. Neither is
	// believed.
	res := upload(h, '/', [['title', 'Me']], [TestFile{'avatar', 'C:\\secret\\me.txt', png},
		TestFile{'photos[]', '1.png', png}, TestFile{'photos[]', '2.png', png}])
	assert res.status == 200, res.body
	assert res.body == 'Me|2|me.txt|${png.len}|image/png|png|true'
	assert kept.path != ''
	assert !os.exists(kept.path), 'the upload at ${kept.path} outlived its request'
}

struct ChangeAvatar {
	avatar ?&Upload
}

fn (f &ChangeAvatar) rules() validation.Rules {
	return validation.rules_for(f, rule.field_named('avatar', rule.max(2)))
}

fn avatar_handler() Handler {
	return fn (mut r Request) Response {
		form := r.validate[ChangeAvatar]() or { return fail(err) }
		if a := form.avatar {
			return text(a.name())
		}
		return text('')
	}
}

fn test_a_field_for_one_upload_takes_only_one() {
	h := avatar_handler()
	// avatar, avatar[] and avatar[0] all upload to avatar.
	large := 'x'.repeat(4 << 10)
	for second in ['avatar', 'avatar[]', 'avatar[0]'] {
		res := upload(h, '/', [][]string{}, [TestFile{'avatar', 'large.png', large},
			TestFile{second, 'small.png', 'x'}])
		assert res.status == 422, second
		assert json_path(res, 'errors') == norm('{"avatar":["The avatar field must be a file."]}')
	}
	res := upload(h, '/', [][]string{}, [TestFile{'avatar[]', 'small.png', 'x'}])
	assert res.status == 200, res.body
	assert res.body == 'small.png'
}

struct BagForm {
	name string
}

fn test_validate_uses_the_form_field_as_error_bag() {
	mut bag := &[]string{}
	h := fn [mut bag] (mut r Request) Response {
		r.bind[BagForm]() or {
			if err is InputError {
				bag << err.bag
			}
			return fail(err)
		}
		return text('ok')
	}
	res := post_json(h, '/', '{"_form": "item-7", "name": 123}')
	assert res.status == 422
	assert *bag == ['item-7']
}

struct TextPayload {
	starts_at time.Time   @[json: 'starts_at']
	on        civil.Date
	amount    num.Decimal
}

fn test_bind_rejects_non_text_values_for_text_fields() {
	h := fn (mut r Request) Response {
		r.bind[TextPayload]() or { return fail(err) }
		return no_content()
	}
	for bad in ['{"a": 1}', 'true', '["x"]'] {
		res := post_json(h, '/', '{"starts_at": ${bad}, "on": ${bad}, "amount": ${bad}}')
		assert res.status == 422
		assert json_path(res, 'errors') == norm('{"starts_at":["The starts at field must be a valid date."],"on":["The on field must be a valid date."],"amount":["The amount field must be a number."]}')
	}
}

struct Appointment {
	starts_at time.Time @[json: 'starts_at']
	ends_at   string    @[json: 'ends_at']
	on        civil.Date
}

fn (f &Appointment) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.ends_at, rule.date_time))
}

fn test_time_fields_use_the_same_format_as_the_date_time_rule() {
	h := fn (mut r Request) Response {
		form := r.validate[Appointment]() or { return fail(err) }
		return Response{
			body: '{"on":"${form.on}","starts_at":"${validation.format_rfc3339_nano(form.starts_at)}"}'
		}
	}
	mut res := post_json(h, '/', '{"starts_at": "2024-02-29t09:30:00-05:00", "ends_at": "2024-02-29t10:30:00-05:00", "on": "2024-02-29"}')
	assert res.status == 200, res.body
	assert res.body == '{"on":"2024-02-29","starts_at":"2024-02-29T14:30:00Z"}'
	res = post_json(h, '/', '{"starts_at": "2024-02-29T09:30:00+01:60", "ends_at": "2024-02-29T10:30:00+01:60", "on": "0000-02-29"}')
	assert_invalid(res, 'starts_at', 'ends_at', 'on')
}

struct DottedMapForm {
	prices map[string]num.Decimal
	data   map[string]map[string]int
	docs   map[string]?&Upload
}

fn (f &DottedMapForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.prices, rule.each(rule.decimal(2))), rule.field(&f.data,
		rule.each(rule.each(rule.min(10)))), rule.field(&f.docs, rule.each(rule.image)))
}

fn test_validate_preserves_exact_map_keys_with_dots() {
	h := fn (mut r Request) Response {
		form := r.validate[DottedMapForm]() or { return fail(err) }
		price := form.prices['item.1'] or { num.Decimal{} }
		return Response{
			body: '{"price":"${price.str()}"}'
		}
	}
	// Trailing zeros of a JSON decimal under a dotted key survive.
	mut res := post_json(h, '/', '{"prices":{"item.1":1.00}}')
	assert res.status == 200, res.body
	assert res.body == '{"price":"1.00"}'
	// A bind mismatch on data["a.b"]["c"] doesn't skip data["a"]["b.c"].
	res = post_json(h, '/', '{"data":{"a.b":{"c":"nope"},"a":{"b.c":3}}}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"data.a.b.c":["The data.a.b.c field must be at least 10.","The data.a.b.c field must be an integer."]}')
	// An upload under a dotted map key binds and validates at docs["a.b"],
	// not docs["a"]["b"].
	res = upload(h, '/', [][]string{}, [TestFile{'docs[a.b]', 'note.txt', 'plain text'}])
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"docs.a.b":["The docs.a.b field must be an image."]}')
	png := [u8(0x89), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48,
		0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00,
		0x90, 0x77, 0x53, 0xde, 0x00, 0x00, 0x00, 0x0c, 0x49, 0x44, 0x41, 0x54, 0x08, 0xd7, 0x63,
		0xf8, 0xcf, 0xc0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xdd, 0x8d, 0xb0, 0x00, 0x00,
		0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82].bytestr()
	named := fn (mut r Request) Response {
		form := r.validate[DottedMapForm]() or { return fail(err) }
		for key, doc in form.docs {
			if key == 'a.b' {
				if d := doc {
					return text(d.name())
				}
			}
		}
		return text('missing')
	}
	res = upload(named, '/', [][]string{}, [TestFile{'docs[a.b]', 'dot.png', png}])
	assert res.status == 200, res.body
	assert res.body == 'dot.png'
}

struct BypassMember {
	role        string
	invite_code string @[json: 'invite_code']
}

fn (m &BypassMember) rules() validation.Rules {
	return validation.rules_for(m, rule.field(&m.role, rule.required, rule.one_of('member', 'admin')),
		rule.field(&m.invite_code, rule.when(m.role == 'admin', rule.required)))
}

struct BypassForm {
	users   map[string]?&BypassMember
	matrix  map[string][]int
	slice   []BypassMember
	choice  string
	choices []validation.Value
	tags    []validation.Value
}

fn (f &BypassForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.matrix, rule.each(rule.each(rule.min(1)))),
		rule.field(&f.choice, rule.one_of('1', '2', '3')), rule.field(&f.choices, rule.one_of('empty',
		'full')), rule.field(&f.tags, rule.contains('empty')))
}

fn test_validation_bypass_payloads() {
	h := validate_handler[BypassForm]()
	// Special map keys must all be validated in JSON and form bodies.
	for key in ['a.b', '*', '', '\\', '1\\', 'a/b', 'a~1b', '__dot__', '__asterisk__'] {
		res := post_json(h, '/', '{"users": {${validation.to_json(key)}: {"role": "admin", "invite_code": ""}}}')
		assert_invalid(res, 'users.${key}.invite_code')
		if key != '' {
			form := post_form(h, '/', 'users[${query_escape(key)}][role]=admin&users[${query_escape(key)}][invite_code]=')
			assert_invalid(form, 'users.${key}.invite_code')
		}
	}
	// Empty brackets parse as a list, which a map field refuses.
	assert_invalid(post_form(h, '/', 'users[][role]=admin'), 'users')
	// Backslash keys in a nested matrix.
	assert_invalid(post_json(h, '/', '{"matrix":{"\\\\":["invalid"],"1\\\\":["invalid"]}}'),
		'matrix.\\.0', 'matrix.1\\.0')
	assert post_json(h, '/', '{"matrix":{"\\\\":[1],"1\\\\":[1]}}').status == 204
	// Duplicate JSON keys are refused before validation.
	assert post_json(h, '/', '{"choice":"1","choice":"evil"}').status == 400
	// Negative or non-canonical numeric keys can't bind into lists.
	for raw in ['{"slice":{"-1":{"role":"admin","invite_code":"ok"}}}',
		'{"slice":{"00":{"role":"admin","invite_code":"ok"}}}',
		'{"slice":{"+0":{"role":"admin","invite_code":"ok"}}}'] {
		assert_invalid(post_json(h, '/', raw), 'slice')
	}
	// Loose comparisons don't pass one_of.
	for bad in [' 1', '1 ', '\t1', '1\n', '01', '+1', '1.0', '1e0'] {
		assert_invalid(post_json(h, '/', '{"choice": ${validation.to_json(bad)}}'), 'choice')
	}
	assert post_json(h, '/', '{"choice": "1"}').status == 204
	// Null and object items don't match "empty" or "".
	assert_invalid(post_json(h, '/', '{"choices":["full",null]}'), 'choices')
	assert_invalid(post_json(h, '/', '{"tags":[null]}'), 'tags')
	assert_invalid(post_json(h, '/', '{"tags":[{}]}'), 'tags')
}

// query_escape is Go's url.QueryEscape, for building test forms.
fn query_escape(s string) string {
	mut out := ''
	for c in s {
		if (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`) || c in [`-`, `_`, `.`, `~`] {
			out += c.ascii_str()
		} else if c == ` ` {
			out += '+'
		} else {
			out += '%' + '${c:02X}'
		}
	}
	return out
}

fn error_keys(res Response) []string {
	data := validation.decode_json(res.body) or { panic(err) }
	errs, _ := validation.child_of(data, 'errors')
	return validation.keys_of(errs)
}

struct BatchGroup {
	items []int
}

fn (g &BatchGroup) rules() validation.Rules {
	return validation.rules_for(g, rule.field(&g.items, rule.each(rule.min(10))))
}

struct BatchForm {
	groups map[string]BatchGroup
}

fn (f &BatchForm) rules() validation.Rules {
	return validation.rules_for(f)
}

fn test_validation_and_binding_cap_accumulated_error_bytes() {
	h := validate_handler[BatchForm]()
	long_key := 'k'.repeat(64 << 10)
	bad_items := []string{len: 300, init: '"not-a-number"'}
	mut res := post_json(h, '/', '{"groups": {"${long_key}": {"items": [${bad_items.join(',')}]}}}')
	assert res.status == 422
	assert res.body.len < 512 << 10
	mut errors := error_keys(res)
	assert errors.len > 0 && errors.len < 10, '${errors.len}'
	rule_items := []string{len: 300, init: '1'}
	res = post_json(h, '/', '{"groups": {"${long_key}": {"items": [${rule_items.join(',')}]}}}')
	assert res.status == 422
	assert res.body.len < 512 << 10
	errors = error_keys(res)
	assert errors.len > 0 && errors.len < 10, '${errors.len}'
	valid_items := []string{len: 300, init: '10'}
	assert post_json(h, '/', '{"groups": {"${long_key}": {"items": [${valid_items.join(',')}]}}}').status == 204
}

struct InlineName {
	name string
}

struct InlineQuery {
	page   int
	status string
}

fn test_validate_into_and_query_into_accept_inline_rules() {
	h := fn (mut r Request) Response {
		mut form := InlineName{}
		r.validate_into(mut form, rule.field(&form.name, rule.required, rule.max(10))) or {
			return fail(err)
		}
		return text(form.name)
	}
	mut res := post_json(h, '/', '{"name": "Acme"}')
	assert res.status == 200 && res.body == 'Acme'
	res = post_json(h, '/', '{"name": ""}')
	assert res.status == 422
	assert json_path(res, 'errors.name.0') == '"The name field is required."'
	res = post_json(h, '/', '{"name": "WayTooLongTeamName"}')
	assert json_path(res, 'errors.name.0') == '"The name field must not be greater than 10 characters."'
	bag := fn (mut r Request) Response {
		mut form := InlineName{}
		r.validate_in_into('rename', mut form, rule.field(&form.name, rule.required)) or {
			if err is InputError {
				return text(err.bag)
			}
			return fail(err)
		}
		return no_content()
	}
	res = post_json(bag, '/', '{}')
	assert res.status == 200 && res.body == 'rename'
	q := fn (mut r Request) Response {
		mut params := InlineQuery{
			page: 1
		}
		r.query_into(mut params, rule.field(&params.page, rule.min(1)), rule.field(&params.status,
			rule.required, rule.one_of('open', 'closed'))) or { return fail(err) }
		return Response{
			body: '{"page":${params.page},"status":${validation.to_json(params.status)}}'
		}
	}
	res = get_query(q, '/?status=open&page=3')
	assert res.status == 200 && res.body == '{"page":3,"status":"open"}'
	res = get_query(q, '/?status=open&page=0')
	assert res.status == 200 && res.body == '{"page":1,"status":"open"}'
	res = get_query(q, '/')
	assert res.status == 400
	assert json_path(res, 'errors.status.0') == '"The status field is required."'
}

// Ported from the Go port's web/validate_transform_test.go. A transform is
// an attribute here: @[laravel.validation.Lowercase].

fn tsend(h Handler, body string) Response {
	mut r := new_request('POST', '/')
	r.header.add_custom('Accept', 'application/json') or { panic(err) }
	r.header.add_custom('Content-Type', 'application/json') or { panic(err) }
	r.body = body
	return respond(h, mut r)
}

fn tnorm(text string) string {
	return validation.to_json(validation.decode_json(text) or { panic('bad JSON: ${text}') })
}

struct NestedContact {
	email string @[laravel.validation.Lowercase]
}

fn (f &NestedContact) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.email, rule.required, rule.email, rule.lowercase))
}

struct EmbeddedTransform {
	region string @[laravel.validation.Uppercase]
}

struct TransformShapes {
	EmbeddedTransform
	email         string                        @[laravel.validation.Lowercase]
	country       string                        @[laravel.validation.Uppercase]
	nickname      ?string                       @[laravel.validation.Lowercase]
	code          validation.Sometimes[string]  @[laravel.validation.Uppercase]
	optional_code validation.Sometimes[?string] @[json: 'optional_code'; laravel.validation.Lowercase]
	invites       []string                      @[laravel.validation.Lowercase]
	pair          [2]string                     @[laravel.validation.Uppercase]
	aliases       map[string]string             @[laravel.validation.Lowercase]
	contact       NestedContact
}

fn (f &TransformShapes) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.email, rule.required, rule.email, rule.lowercase),
		rule.field(&f.country, rule.required, rule.size(2), rule.uppercase, rule.one_of('US',
		'CA')), rule.field(&f.invites, rule.each(rule.email, rule.distinct)))
}

fn opt_json(v ?string) string {
	if s := v {
		return validation.to_json(s)
	}
	return 'null'
}

fn test_transforms_apply_to_strings_wrappers_collections_embedded_and_nested_structs() {
	h := through(fn (mut r Request) Response {
		form := r.validate[TransformShapes]() or { return fail(err) }
		mut aliases := map[string]validation.Value{}
		for k, v in form.aliases {
			aliases[k] = v
		}
		return Response{
			body: '{"aliases":${validation.to_json(aliases)},"code":${validation.to_json(form.code.value)},"contact":{"email":${validation.to_json(form.contact.email)}},"country":${validation.to_json(form.country)},"email":${validation.to_json(form.email)},"invites":${validation.to_json(form.invites.map(validation.Value(it)))},"nickname":${opt_json(form.nickname)},"optional_code":${opt_json(form.optional_code.value)},"pair":${validation.to_json(form.pair[..].map(validation.Value(it)))},"region":${validation.to_json(form.region)}}'
		}
	}, [Middleware(TrimStringsForTest{}), ConvertEmptyStringsForTest{}])
	mut res := tsend(h, '{"region": "us-east", "email": "  Taylor@Example.COM  ", "country": "us", "nickname": "ÜBER", "code": "ab-1", "optional_code": "XyZ", "invites": ["Alice@Example.com", "BOB@EXAMPLE.COM"], "pair": ["aa", "über"], "aliases": {"Primary": "Admin@Example.com"}, "contact": {"email": "Nested@Example.com"}}')
	assert res.status == 200, res.body
	assert tnorm(res.body) == tnorm('{"region": "US-EAST", "email": "taylor@example.com", "country": "US", "nickname": "über", "code": "AB-1", "optional_code": "xyz", "invites": ["alice@example.com", "bob@example.com"], "pair": ["AA", "ÜBER"], "aliases": {"Primary": "admin@example.com"}, "contact": {"email": "nested@example.com"}}')
	// distinct sees the duplicates that lower case makes.
	res = tsend(h, '{"email": "taylor@example.com", "country": "us", "invites": ["Alice@Example.com", "alice@example.com"], "pair": ["a", "b"], "contact": {"email": "b@example.com"}}')
	assert_invalid(res, 'invites.0', 'invites.1')
}

struct DynamicTransformForm {
	email        string @[laravel.validation.Lowercase]
	backup_email string @[json: 'backup_email'; laravel.validation.Lowercase]
	role         string @[laravel.validation.Lowercase]
	badge        string
	note         string
}

fn (f &DynamicTransformForm) request_rules(mut r Request) !validation.Rules {
	exact_domain := rule.func(fn (_ context.Context, f validation.Field) ! {
		if !f.str().ends_with('@example.com') {
			return f.fail('The :attribute domain is not allowed.')
		}
	})
	mut note_rules := [validation.Rule(rule.required)]
	if f.role == 'admin' {
		note_rules << rule.min(5)
	}
	return validation.rules_for(f, rule.field(&f.email, rule.required, rule.email, rule.confirmed,
		exact_domain), rule.field(&f.backup_email, rule.email, rule.different(&f.email)),
		rule.field(&f.role, rule.required), rule.field(&f.badge, rule.when(f.role == 'admin',
		rule.required)), rule.field(&f.note, ...note_rules))
}

fn test_transforms_run_before_confirmed_custom_dynamic_and_cross_field_rules() {
	h := fn (mut r Request) Response {
		form := r.validate[DynamicTransformForm]() or { return fail(err) }
		return Response{
			body: '{"backup_email":${validation.to_json(form.backup_email)},"badge":${validation.to_json(form.badge)},"email":${validation.to_json(form.email)},"note":${validation.to_json(form.note)},"role":${validation.to_json(form.role)}}'
		}
	}
	mut res := tsend(h, '{"email": "Taylor@EXAMPLE.COM", "email_confirmation": "taylor@Example.com", "backup_email": "Backup@Example.com", "role": "ADMIN", "badge": "A-1", "note": "hello world"}')
	assert res.status == 200, res.body
	assert res.body == '{"backup_email":"backup@example.com","badge":"A-1","email":"taylor@example.com","note":"hello world","role":"admin"}'
	res = tsend(h, '{"email": "Taylor@EXAMPLE.COM", "email_confirmation": "other@example.com", "backup_email": "taylor@example.com", "role": "ADMIN", "note": "hi"}')
	assert_invalid(res, 'email', 'backup_email', 'badge', 'note')
}

struct BindTransformItem {
	sku   string  @[laravel.validation.Uppercase]
	email ?string @[laravel.validation.Lowercase]
}

struct QueryTransformFilters {
	status  string  @[laravel.validation.Lowercase]
	country ?string @[laravel.validation.Uppercase]
}

fn (f &QueryTransformFilters) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.status, rule.one_of('all', 'active', 'archived')))
}

fn test_transforms_apply_in_bind_middleware_and_query() {
	capture := MiddlewareFunc{
		f: fn (mut r Request, next Next) Response {
			item := r.bind[BindTransformItem]() or { return fail(err) }
			return next(mut r).with_header('X-Middleware-SKU', item.sku)
		}
	}
	h := through(fn (mut r Request) Response {
		item := r.bind[BindTransformItem]() or { return fail(err) }
		return Response{
			body: '{"email":${opt_json(item.email)},"sku":${validation.to_json(item.sku)}}'
		}
	}, [Middleware(capture)])
	res := tsend(h, '{"sku": "ab-12", "email": "Sales@Example.com"}')
	assert res.status == 200, res.body
	assert res.header.get_custom('X-Middleware-SKU') or { '' } == 'AB-12'
	assert res.body == '{"email":"sales@example.com","sku":"AB-12"}'
	q := fn (mut r Request) Response {
		mut f := QueryTransformFilters{
			status: 'all'
		}
		r.query_into(mut f) or { return fail(err) }
		return Response{
			body: '{"country":${opt_json(f.country)},"status":${validation.to_json(f.status)}}'
		}
	}
	mut r := new_request('GET', '/?status=ACTIVE&country=us')
	assert respond(q, mut r).body == '{"country":"US","status":"active"}'
	r = new_request('GET', '/?status=INVALID')
	assert respond(q, mut r).body == '{"country":null,"status":"all"}'
}

struct EachConfirmedTransformForm {
	tags map[string]string @[laravel.validation.Lowercase]
}

fn (f &EachConfirmedTransformForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.tags, rule.each(rule.confirmed)))
}

fn test_transformed_confirmation_scales_linearly() {
	h := fn (mut r Request) Response {
		r.validate[EachConfirmedTransformForm]() or { return fail(err) }
		return no_content()
	}
	mut tags := []string{}
	for i in 0 .. 900 {
		tags << '"${i}": "a"'
	}
	tags << '"*_confirmation": "${'A'.repeat(200_000)}"'
	sw := time.new_stopwatch()
	assert tsend(h, '{"tags": {${tags.join(',')}}}').status == 422
	assert sw.elapsed() < 2 * time.second, '${sw.elapsed()}'
	email := fn (mut r Request) Response {
		r.validate[DynamicTransformForm]() or { return fail(err) }
		return no_content()
	}
	res := tsend(email, '{"email": "Taylor@Example.COM", "email_confirmation": {"nested": ["Taylor@Example.COM"]}, "role": "member", "note": "hello"}')
	assert_invalid(res, 'email')
}

// Ported from the Go port's web/validate_shapes_test.go: lists, fixed
// arrays, nulls and uploads bind only items the rules checked.

struct ArrayAndBoundsForm {
	codes    [2]int
	items    [2]StoreOrderItem
	signed   i64
	unsigned u64
	addr     validation.Sometimes[EditProfileAddress]
	opt_addr validation.Sometimes[?EditProfileAddress] @[json: 'opt_addr']
	list     []EditProfileAddress
}

fn (f &ArrayAndBoundsForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.codes, rule.each(rule.min(1))), rule.field(&f.unsigned,
		rule.max(u64(18446744073709551615))))
}

fn test_bind_arrays_exact_integers_u64_and_null_value_structs() {
	h := fn (mut r Request) Response {
		form := r.validate[ArrayAndBoundsForm]() or { return fail(err) }
		opt_nil := if _ := form.opt_addr.value { false } else { true }
		return Response{
			body: '{"codes":[${form.codes[0]},${form.codes[1]}],"opt_nil":${opt_nil},"opt_pres":${form.opt_addr.present},"signed":${form.signed},"unsigned":"${form.unsigned}"}'
		}
	}
	mut res := post_json(h, '/', '{"codes": [10, 20], "items": [{"quantity": 1}, {"quantity": 2}], "signed": 9007199254740993.0, "unsigned": 18446744073709551615, "opt_addr": null}')
	assert res.status == 200, res.body
	assert res.body == '{"codes":[10,20],"opt_nil":true,"opt_pres":true,"signed":9007199254740993,"unsigned":"18446744073709551615"}'
	res = post_json(h, '/', '{"codes": [1, 2, 3], "items": [{"quantity": 1}, {"quantity": 0}], "signed": 9223372036854775808, "unsigned": 18446744073709551616, "addr": null, "list": [null]}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"codes":["The codes field must not have more than 2 items."],"items.1.quantity":["The quantity of item #2 field must be at least 1."],"signed":["The signed field must be an integer."],"unsigned":["The unsigned field must be an integer."],"addr":["The addr field is required."],"list.0":["The list.0 field is required."]}')
	res = post_json(h, '/', '{"codes": "not-an-array", "items": [{"quantity": 1}, {"quantity": 1}], "signed": 9007199254740993.5, "unsigned": -1}')
	assert res.status == 422
	assert json_path(res, 'errors.codes') == norm('["The codes field must be a list."]')
	assert json_path(res, 'errors.signed') == norm('["The signed field must be an integer."]')
	assert json_path(res, 'errors.unsigned') == norm('["The unsigned field must be at least 0."]')
}

struct SparseArrayItem {
	name string
	role string
}

fn (f &SparseArrayItem) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.name, rule.required), rule.field(&f.role,
		rule.required))
}

struct SparseArrayForm {
	items [2]SparseArrayItem
}

fn test_a_sparse_form_index_on_a_fixed_array_validates_the_slot_left_out() {
	res := post_form(validate_handler[SparseArrayForm](), '/', 'items[1][name]=ok&items[1][role]=user')
	assert_invalid(res, 'items.0.name', 'items.0.role')
}

struct PairItem {
	a int
}

struct FixedArrayRulesForm {
	codes [3]int
	ptrs  [3]?int
	pairs [2]PairItem
}

fn (f &FixedArrayRulesForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.codes, rule.doesnt_contain(0), rule.one_of(10,
		20, 30), rule.each(rule.required, rule.min(10), rule.not_one_of(0), rule.distinct)),
		rule.field(&f.ptrs, rule.each(rule.required)), rule.field(&f.pairs, rule.each(rule.distinct)))
}

fn test_fixed_array_slots_left_out_cant_bypass_rules_or_keep_stale_data() {
	mut stale := &[]string{}
	h := fn [mut stale] (mut r Request) Response {
		mut form := FixedArrayRulesForm{
			codes: [99, 98, 97]!
		}
		r.validate_into(mut form) or {
			if form.codes[1] != 0 || form.codes[2] != 0 {
				stale << '${form.codes}'
			}
			return fail(err)
		}
		return Response{
			body: '[${form.codes[0]},${form.codes[1]},${form.codes[2]}]'
		}
	}
	res := post_json(h, '/', '{"codes": [20], "ptrs": [20], "pairs": [{"a": 0}]}')
	assert_invalid(res, 'codes.1', 'codes.2', 'ptrs.1', 'ptrs.2', 'pairs.0')
	assert stale.len == 0, '${stale}'
	ok := post_json(h, '/', '{"codes": [10, 20, 30], "ptrs": [1, 2, 3], "pairs": [{"a": 1}, {"a": 2}]}')
	assert ok.status == 200, ok.body
	assert ok.body == '[10,20,30]'
}

struct FixedPtrArrayInForm {
	codes [3]?int
}

fn (f &FixedPtrArrayInForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.codes, rule.one_of(1, 2)))
}

fn test_one_of_on_a_fixed_array_refuses_slots_left_out() {
	h := validate_handler[FixedPtrArrayInForm]()
	assert_invalid(post_json(h, '/', '{"codes": [1]}'), 'codes')
	assert post_json(h, '/', '{"codes": [1, 2, 1]}').status == 204
}

struct ListShapeForm {
	tags   []string
	fixed  [2]string
	fixed3 [3]string
}

fn (f &ListShapeForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.tags, rule.list), rule.field(&f.fixed, rule.list),
		rule.field(&f.fixed3, rule.list))
}

fn test_the_list_rule_refuses_sparse_maps_on_lists_and_arrays() {
	h := validate_handler[ListShapeForm]()
	mut res := post_form(h, '/', 'tags[0]=a&tags[2]=b')
	assert res.status == 422
	assert json_path(res, 'errors.tags') == norm('["The tags field must be a list."]')
	for name in ['tags', 'fixed', 'fixed3'] {
		res = post_json(h, '/', '{"${name}": {"0": "a", "2": "b"}}')
		assert res.status == 422
		assert json_path(res, 'errors.${name}') == norm('["The ${name} field must be a list."]')
	}
	assert post_json(h, '/', '{"tags": ["a", "b"], "fixed": ["x", "y"], "fixed3": ["p", "q", "r"]}').status == 204
	assert post_form(h, '/', 'tags[0]=a&tags[1]=b&fixed[0]=x&fixed[1]=y').status == 204
	direct := ListShapeForm{
		tags:   ['a', 'b']
		fixed:  ['x', 'y']!
		fixed3: ['p', 'q', 'r']!
	}
	errs := validation.Validator{}.validate(context.background(), validation.Input{
		target: validation.target(&direct)
	}) or { panic(err) }
	assert errs.len == 0, '${errs}'
}

struct InvalidAncestorEachForm {
	items []int
	fixed [2]int
}

fn (f &InvalidAncestorEachForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.items, rule.each(rule.min(10))), rule.field(&f.fixed,
		rule.each(rule.min(10))))
}

fn test_an_invalid_ancestor_skips_its_childrens_each_rules() {
	res := post_json(validate_handler[InvalidAncestorEachForm](), '/', '{"items": {"a": 1}, "fixed": [1, 2, 3]}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"items":["The items field must be a list."],"fixed":["The fixed field must not have more than 2 items."]}')
}

struct DocsForm {
	docs []&Upload
}

fn test_nested_numeric_upload_conflicts_fail_every_time() {
	h := fn (mut r Request) Response {
		form := r.validate[DocsForm]() or { return fail(err) }
		return Response{
			body: '{"count":${form.docs.len}}'
		}
	}
	for _ in 0 .. 20 {
		res := upload(h, '/', [][]string{}, [TestFile{'docs[0]', 'a.txt', 'a'},
			TestFile{'docs[0][0]', 'b.txt', 'b'}])
		assert res.status == 422
		assert json_path(res, 'errors.docs') == norm('["The docs field must be a file."]')
	}
	mut res := upload(h, '/', [][]string{}, [TestFile{'docs', 'a.txt', 'a'},
		TestFile{'docs[0]', 'b.txt', 'b'}])
	assert res.status == 422
	assert json_path(res, 'errors.docs') == norm('["The docs field must be a file."]')
	res = upload(h, '/', [][]string{}, [TestFile{'docs[0]', 'a.txt', 'a'},
		TestFile{'docs[1]', 'b.txt', 'b'}])
	assert res.status == 200, res.body
	assert res.body == '{"count":2}'
}

struct ValidateIntoClearForm {
	title string
	count int
	note  ?string
	tags  []string
	meta  map[string]string
	codes [2]int
	at    time.Time
	opt   validation.Sometimes[?string]
	// secret is V's unexported field: input never reaches it.
	secret string @[skip]
}

fn (f &ValidateIntoClearForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.title, rule.max(50)))
}

fn test_validate_into_clears_fields_the_input_sends_null_or_leaves_out() {
	h := fn (mut r Request) Response {
		mut form := ValidateIntoClearForm{
			title: 'stale-title'
			count: 42
			note:  'stale-note'
			tags:  ['a']
			meta:  {
				'k': 'v'
			}
			codes: [1, 2]!
			at:    time.unix(1767225600)
			opt:    validation.Sometimes[?string]{
				value:   'stale-opt'
				present: true
			}
			secret: 'keep-me'
		}
		r.validate_into(mut form) or { return fail(err) }
		note_nil := if _ := form.note { false } else { true }
		opt_nil := if _ := form.opt.value { false } else { true }
		return Response{
			body: '{"at_zero":${form.at.unix() == time.Time{}.unix()},"codes":[${form.codes[0]},${form.codes[1]}],"count":${form.count},"meta_len":${form.meta.len},"note_nil":${note_nil},"opt_nil":${opt_nil},"opt_present":${form.opt.present},"secret":"${form.secret}","tags_len":${form.tags.len},"title":${validation.to_json(form.title)}}'
		}
	}
	mut res := post_json(h, '/', '{"title": null, "count": null, "note": null, "tags": null, "meta": null, "codes": null, "at": null, "opt": null}')
	assert res.status == 200, res.body
	assert res.body == '{"at_zero":true,"codes":[0,0],"count":0,"meta_len":0,"note_nil":true,"opt_nil":true,"opt_present":true,"secret":"keep-me","tags_len":0,"title":""}'
	res = post_json(h, '/', '{}')
	assert res.status == 200, res.body
	assert res.body == '{"at_zero":true,"codes":[0,0],"count":0,"meta_len":0,"note_nil":true,"opt_nil":true,"opt_present":false,"secret":"keep-me","tags_len":0,"title":""}'
}

struct QueryOptForm {
	opt validation.Sometimes[?string]
}

fn test_query_into_clears_an_option_sent_null() {
	h := through(fn (mut r Request) Response {
		mut q := QueryOptForm{
			opt: validation.Sometimes[?string]{
				value:   'stale'
				present: true
			}
		}
		r.query_into(mut q) or { return fail(err) }
		is_nil := if _ := q.opt.value { false } else { true }
		return Response{
			body: '{"is_nil":${is_nil},"present":${q.opt.present}}'
		}
	}, [Middleware(ConvertEmptyStringsForTest{})])
	res := get_query(h, '/?opt=')
	assert res.status == 200, res.body
	assert res.body == '{"is_nil":true,"present":true}'
}

struct NullItemMessagesForm {
	tags  []string
	ids   []i64
	codes [2]int
	age   validation.Sometimes[int]
}

fn (f &NullItemMessagesForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.tags, rule.each(rule.required.message("Tag #:position can't be blank."),
		rule.distinct.message('Tag #:position is listed twice.')).label('tag').invalid('Tag #:position must be text.')),
		rule.field(&f.ids, rule.each(rule.min(1)).invalid('ID #:position must be a number.')),
		rule.field(&f.codes, rule.each(rule.required.message('Code #:position is required.'),
		rule.min(1)).invalid('Code #:position must be a number.')), rule.field(&f.age,
		rule.required.message('Please provide an age.'), rule.min(1)).invalid('Age must be a whole number.'))
}

fn test_null_items_take_the_required_message_not_the_invalid_one() {
	h := through(fn (mut r Request) Response {
		r.validate[NullItemMessagesForm]() or { return fail(err) }
		return no_content()
	}, [Middleware(ConvertEmptyStringsForTest{})])
	mut res := post_json(h, '/', '{"tags": ["a", "", "a"], "ids": [null], "codes": [10], "age": null}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"tags.0":["Tag #1 is listed twice."],"tags.1":["Tag #2 can\'t be blank."],"tags.2":["Tag #3 is listed twice."],"ids.0":["The ids.0 field is required."],"codes.1":["Code #2 is required."],"age":["Please provide an age."]}')
	res = post_json(h, '/', '{"tags": ["a", null], "ids": [1], "codes": [10, 20]}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"tags.1":["Tag #2 can\'t be blank."]}')
	res = post_json(h, '/', '{"tags": ["a", 123], "ids": ["bad"], "codes": [10, "bad"], "age": "abc"}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"tags.1":["Tag #2 must be text."],"ids.0":["ID #1 must be a number."],"codes.1":["Code #2 must be a number."],"age":["Age must be a whole number."]}')
}

// Ported from the Go port's web/validate_compare_test.go: distinct, same,
// different and confirmed compare the values input bound. V has no text
// unmarshalers, so Go's normSlug and opaqueToken cases are left out; a
// @[skip] field is V's unexported one, and validation.Value is Go's any.

struct CompositePair {
	id   int
	flag bool
}

struct CompositeEvent {
	at    time.Time
	price num.Decimal
}

struct CompositeDistinctAndCompareForm {
	pairs  []CompositePair
	groups [][]int
	maps   []map[string]int
	events []CompositeEvent
	first  CompositeEvent
	second CompositeEvent
}

fn (f &CompositeDistinctAndCompareForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.pairs, rule.each(rule.distinct)), rule.field(&f.groups,
		rule.each(rule.distinct)), rule.field(&f.maps, rule.each(rule.distinct)), rule.field(&f.events,
		rule.each(rule.distinct)), rule.field(&f.second, rule.different(&f.first)))
}

fn test_distinct_and_different_compare_composite_values_by_their_canonical_form() {
	h := validate_handler[CompositeDistinctAndCompareForm]()
	res := post_json(h, '/', '{"pairs": [{"id": 1, "flag": true}, {"id": "01", "flag": "yes", "ignored": 123}], "groups": [[1], ["01"]], "maps": [{"a": 1}, {"a": "01"}], "events": [{"at": "2026-01-01T12:00:00Z", "price": "1.0"}, {"at": "2026-01-01T13:00:00+01:00", "price": "1.00"}], "first": {"at": "2026-01-01T12:00:00Z", "price": "1.0"}, "second": {"at": "2026-01-01T13:00:00+01:00", "price": "1.00"}}')
	assert_invalid(res, 'pairs.0', 'pairs.1', 'groups.0', 'groups.1', 'maps.0', 'maps.1',
		'events.0', 'events.1', 'second')
	ok := post_json(h, '/', '{"pairs": [{"id": 1, "flag": true}, {"id": 2, "flag": true}], "groups": [[1], [2]], "maps": [{"a": 1}, {"a": 2}], "events": [{"at": "2026-01-01T12:00:00Z", "price": "1.0"}, {"at": "2026-01-01T12:00:00Z", "price": "2.0"}], "first": {"at": "2026-01-01T12:00:00Z", "price": "1.0"}, "second": {"at": "2026-01-01T14:00:00Z", "price": "1.00"}}')
	assert ok.status == 204, ok.body
}

struct ItemWithSkippedField {
	meta  string @[skip]
	price num.Decimal
	at    time.Time
	id    ?int
}

struct SkippedFieldsCompareForm {
	items []ItemWithSkippedField
	a     ItemWithSkippedField
	b     ItemWithSkippedField
}

fn (f &SkippedFieldsCompareForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.items, rule.each(rule.distinct)), rule.field(&f.a,
		rule.different(&f.b)))
}

fn test_skipped_fields_still_count_in_distinct_and_different() {
	h := validate_handler[SkippedFieldsCompareForm]()
	res := post_json(h, '/', '{"items": [{"price": "10.00", "at": "2026-01-01T00:00:00Z", "id": 7}, {"price": "10", "at": "2026-01-01T02:00:00+02:00", "id": 7}], "a": {"price": "25.00", "at": "2026-06-01T12:00:00Z", "id": 3}, "b": {"price": "25", "at": "2026-06-01T14:00:00+02:00", "id": 3}}')
	assert_invalid(res, 'items.0', 'items.1', 'a')
	ok := post_json(h, '/', '{"items": [{"price": "10.00", "at": "2026-01-01T00:00:00Z", "id": 7}, {"price": "10.01", "at": "2026-01-01T00:00:00Z", "id": 7}], "a": {"price": "25.00", "at": "2026-06-01T12:00:00Z", "id": 3}, "b": {"price": "25.00", "at": "2026-06-01T12:00:00Z", "id": 4}}')
	assert ok.status == 204, ok.body
	into := fn (mut r Request) Response {
		mut form := SkippedFieldsCompareForm{
			a: ItemWithSkippedField{
				meta: 'first'
			}
			b: ItemWithSkippedField{
				meta: 'second'
			}
		}
		r.validate_into(mut form) or { return fail(err) }
		return Response{
			body: '{"a":"${form.a.meta}","b":"${form.b.meta}"}'
		}
	}
	got := post_json(into, '/', '{"a": {"price": "25.00", "at": "2026-06-01T12:00:00Z", "id": 3}, "b": {"price": "25", "at": "2026-06-01T14:00:00+02:00", "id": 3}}')
	assert got.status == 200, got.body
	assert got.body == '{"a":"first","b":"second"}'
}

enum CompareRole {
	user
	admin
}

struct CompareRoleForm {
	role  CompareRole
	roles []CompareRole
}

fn (f &CompareRoleForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.role, rule.required, rule.not_one_of(CompareRole.admin)),
		rule.field(&f.roles, rule.doesnt_contain(CompareRole.admin)))
}

fn test_enums_cant_slip_past_not_one_of_or_doesnt_contain() {
	h := validate_handler[CompareRoleForm]()
	assert_invalid(post_json(h, '/', '{"role": "admin", "roles": ["user", "admin"]}'), 'role',
		'roles')
	assert post_json(h, '/', '{"role": "user", "roles": ["user"]}').status == 204
}

struct MixedEqualityForm {
	from_id    i64
	to_any     validation.Value
	role       string
	other_role validation.Value
	any_a      validation.Value
	any_b      validation.Value
	code       int
	day        civil.Date
	at         time.Time
}

fn (f &MixedEqualityForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.from_id, rule.different(&f.to_any)), rule.field(&f.role,
		rule.different(&f.other_role), rule.confirmed), rule.field(&f.any_a, rule.different(&f.any_b)),
		rule.field(&f.code, rule.confirmed), rule.field(&f.day, rule.confirmed), rule.field(&f.at,
		rule.confirmed))
}

fn test_equal_fields_across_concrete_and_dynamic_values_and_undeclared_confirmations() {
	h := fn (mut r Request) Response {
		r.validate[MixedEqualityForm]() or { return fail(err) }
		return Response{
			body: 'ok'
		}
	}
	mut res := post_json(h, '/', '{"from_id": 42, "to_any": 42, "role": "admin", "role_confirmation": "admin", "other_role": "admin", "any_a": 9007199254740994, "any_b": 9007199254740994.0, "code": 42, "code_confirmation": 42, "day": "2026-01-02", "day_confirmation": "2026-01-02", "at": "2026-01-02T03:04:05Z", "at_confirmation": "2026-01-02T05:04:05+02:00"}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"from_id":["The from id field and to any must be different."],"role":["The role field and other role must be different."],"any_a":["The any a field and any b must be different."]}')
	res = post_json(h, '/', '{"from_id": 42, "to_any": 43, "role": "admin", "role_confirmation": "admin", "other_role": "user", "any_a": 9007199254740992, "any_b": 9007199254740992.5, "code": 42, "code_confirmation": 42, "day": "2026-01-02", "day_confirmation": "2026-01-02", "at": "2026-01-02T03:04:05Z", "at_confirmation": "2026-01-02T05:04:05+02:00"}')
	assert res.status == 200, res.body
	res = post_json(h, '/', '{"role": "admin", "role_confirmation": "guest", "code": 42, "code_confirmation": 99}')
	assert_invalid(res, 'role', 'code')
}

type DefinedRole = string
type DefinedFlag = bool

struct DefinedTypesForm {
	role_a    DefinedRole
	role_b    string
	same_role string
	flag_a    DefinedFlag
	flag_b    bool
	same_flag bool
}

fn (f &DefinedTypesForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.role_b, rule.different(&f.role_a)), rule.field(&f.same_role,
		rule.same(&f.role_a)), rule.field(&f.flag_b, rule.different(&f.flag_a)), rule.field(&f.same_flag,
		rule.same(&f.flag_a)))
}

fn test_alias_types_compare_as_the_types_they_name() {
	h := validate_handler[DefinedTypesForm]()
	assert_invalid(post_json(h, '/', '{"role_a": "admin", "role_b": "admin", "same_role": "guest", "flag_a": true, "flag_b": true, "same_flag": false}'),
		'role_b', 'same_role', 'flag_b', 'same_flag')
	ok := post_json(h, '/', '{"role_a": "admin", "role_b": "guest", "same_role": "admin", "flag_a": true, "flag_b": false, "same_flag": true}')
	assert ok.status == 204, ok.body
}

// Ported from the Go port's web/validate_numbers_test.go: numbers are
// checked exactly, whatever their JSON spelling. V has no big integer
// field type, so Go's big.Int cases are left out.

struct TransferForm {
	from_account_id i64
	to_account_id   i64
	account_ids     []i64
	flags           []bool
	admin           bool
	blocked_id      i64
	starts_at       time.Time
	ends_at         time.Time
	amount          num.Decimal
	limit           i64
}

fn (f &TransferForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.to_account_id, rule.different(&f.from_account_id)),
		rule.field(&f.account_ids, rule.doesnt_contain(i64(1)), rule.each(rule.distinct)),
		rule.field(&f.flags, rule.doesnt_contain(true), rule.each(rule.distinct)), rule.field(&f.admin,
		rule.not_one_of(true)), rule.field(&f.blocked_id, rule.not_one_of(i64(1))), rule.field(&f.ends_at,
		rule.different(&f.starts_at)), rule.field(&f.amount, rule.max(100)), rule.field(&f.limit,
		rule.max(i64(9007199254740992))))
}

fn test_coercion_and_precision_cant_slip_past_the_rules() {
	h := validate_handler[TransferForm]()
	res := post_json(h, '/', '{"from_account_id": 42, "to_account_id": "042", "account_ids": ["1", "01", "+1"], "flags": ["yes", "on", "TRUE"], "admin": "yes", "blocked_id": "+1", "starts_at": "2026-01-01T13:00:00+01:00", "ends_at": "2026-01-01T12:00:00Z", "amount": 100.00000000000000001, "limit": 9007199254740993}')
	assert_invalid(res, 'to_account_id', 'account_ids', 'account_ids.0', 'account_ids.1',
		'account_ids.2', 'flags', 'flags.0', 'flags.1', 'flags.2', 'admin', 'blocked_id',
		'ends_at', 'amount', 'limit')
	ok := post_json(h, '/', '{"from_account_id": 42, "to_account_id": "43", "account_ids": ["2", "3"], "flags": ["no"], "admin": "no", "blocked_id": "2", "starts_at": "2026-01-01T12:00:00Z", "ends_at": "2026-01-01T13:00:00Z", "amount": 100.00, "limit": 9007199254740992}')
	assert ok.status == 204, ok.body
}

struct StrictBoolForm {
	opt   validation.Sometimes[bool]
	ptr   ?bool
	flags []bool
	plain bool
}

fn (f &StrictBoolForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.opt, rule.one_of(true)), rule.field_named('ptr',
		rule.not_one_of(false)), rule.field(&f.flags, rule.each(rule.boolean)), rule.field(&f.plain,
		rule.func(fn (_ context.Context, f validation.Field) ! {
		return f.fail('must not bypass')
	})))
}

fn test_an_empty_string_isnt_false() {
	res := post_json(validate_handler[StrictBoolForm](), '/', '{"opt": "", "ptr": "", "flags": [""], "plain": ""}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"opt":["The opt field must be true or false."],"ptr":["The ptr field must be true or false."],"flags.0":["The flags.0 field must be true or false."],"plain":["The plain field must be true or false."]}')
}

struct FloatPrecisionForm {
	cap    f64
	amount f64
	zero   f32
	rate   f32
	limit  f32
	score  f32
}

fn (f &FloatPrecisionForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.amount, rule.lt(&f.cap)), rule.field(&f.rate,
		rule.gt(&f.zero)), rule.field(&f.score, rule.lt(&f.limit), rule.max(f32(0.9999999))))
}

fn test_float_rounding_cant_slip_past_comparisons() {
	h := validate_handler[FloatPrecisionForm]()
	assert_invalid(post_json(h, '/', '{"cap": 1, "amount": 0.99999999999999999, "zero": 0, "rate": 1e-50, "limit": 1, "score": 0.99999999}'),
		'amount', 'rate', 'score')
	ok := post_json(h, '/', '{"cap": 1, "amount": 0.5, "zero": 0, "rate": 0.25, "limit": 1, "score": 0.5}')
	assert ok.status == 204, ok.body
}

type RateF32 = f32
type AmountF64 = f64

struct FractionalFloatIntegerForm {
	raw32  f32
	rate   RateF32
	amount AmountF64
}

fn (f &FractionalFloatIntegerForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.raw32, rule.integer), rule.field(&f.rate,
		rule.integer), rule.field(&f.amount, rule.integer))
}

fn test_integer_refuses_fractional_floats_and_float_aliases() {
	h := validate_handler[FractionalFloatIntegerForm]()
	assert_invalid(post_json(h, '/', '{"raw32": 16777216.5, "rate": 16777216.5, "amount": 9007199254740992.5}'),
		'raw32', 'rate', 'amount')
	ok := post_json(h, '/', '{"raw32": 16777216, "rate": 42, "amount": 9007199254740992}')
	assert ok.status == 204, ok.body
}

struct U64Payload {
	a   u64
	b   u64
	dec num.Decimal
}

struct U64PrecisionForm {
	max_check u64
	in_check  u64
	signed    i64
	exact_dec num.Decimal
}

fn (f &U64PrecisionForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.max_check, rule.max(u64(9223372036854775808))),
		rule.field(&f.in_check, rule.one_of(u64(9223372036854775808))))
}

fn test_json_u64_keeps_exact_precision_and_i64_refuses_underflow() {
	bind := fn (mut r Request) Response {
		mut payload := U64Payload{}
		r.bind_into(mut payload) or { return fail(err) }
		return Response{
			body: '{"a":"${payload.a}","b":"${payload.b}","dec":"${payload.dec.str()}"}'
		}
	}
	got := post_json(bind, '/', '{"a": 9223372036854776000, "b": 18446744073709550000, "dec": -9223372036854776000}')
	assert got.status == 200, got.body
	assert got.body == '{"a":"9223372036854776000","b":"18446744073709550000","dec":"-9223372036854776000"}'
	h := fn (mut r Request) Response {
		form := r.validate[U64PrecisionForm]() or { return fail(err) }
		return Response{
			body: '{"exact_dec":"${form.exact_dec.str()}","in_check":"${form.in_check}","max_check":"${form.max_check}","signed":"${form.signed}"}'
		}
	}
	res := post_json(h, '/', '{"max_check": 9223372036854776000, "in_check": 9223372036854776000, "signed": -9223372036854776000}')
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"max_check":["The max check field must not be greater than 9223372036854775808."],"in_check":["The selected in check is invalid."],"signed":["The signed field must be an integer."]}')
	ok := post_json(h, '/', '{"max_check": 9223372036854775808, "in_check": 9223372036854775808, "signed": -9223372036854775808, "exact_dec": 9223372036854776000}')
	assert ok.status == 200, ok.body
	assert ok.body == '{"exact_dec":"9223372036854776000","in_check":"9223372036854775808","max_check":"9223372036854775808","signed":"-9223372036854775808"}'
}

struct NumberTextRulesForm {
	amount   num.Decimal
	id       u64
	float_in f64
	items    []int
}

fn (f &NumberTextRulesForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.amount, rule.integer, rule.digits(2), rule.alpha_num,
		rule.not_regex(r'\.'), rule.ends_with('0'), rule.doesnt_end_with('1')), rule.field(&f.id,
		rule.integer, rule.ends_with('000'), rule.doesnt_end_with('5')), rule.field(&f.items,
		rule.each(rule.distinct)))
}

fn test_number_text_rules_see_exact_text_and_exponents_stay_bounded() {
	h := validate_handler[NumberTextRulesForm]()
	assert_invalid(post_json(h, '/', '{"amount": 10.000000000000000001, "id": 18446744073709551615, "float_in": "1_000", "items": ["1e1000000000", 1]}'),
		'amount', 'id', 'float_in', 'items.0')
	assert_invalid(post_json(h, '/', '{"float_in": "0x1p10"}'), 'float_in')
}

struct LargeDecimalForm {
	amount num.Decimal
	limit  num.Decimal
}

fn (f &LargeDecimalForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.amount, rule.required, rule.min(0), rule.lt(&f.limit)),
		rule.field(&f.limit, rule.required, rule.gt(&f.amount)))
}

fn test_large_decimals_validate_end_to_end() {
	h := validate_handler[LargeDecimalForm]()
	ok := post_json(h, '/', '{"amount": "1e400", "limit": "1e500"}')
	assert ok.status == 204, ok.body
	assert_invalid(post_json(h, '/', '{"amount": "1e500", "limit": "1e400"}'), 'amount', 'limit')
}

struct HugeForm {
	amount num.Decimal
	raw    string
}

fn test_a_huge_decimal_mantissa_fails_quickly() {
	h := fn (mut r Request) Response {
		mut f := HugeForm{}
		r.validate_into(mut f) or { return fail(err) }
		rules := validation.rules_for(&f, rule.field(&f.raw, rule.min(1)))
		mut data := map[string]validation.Value{}
		data['raw'] = validation.Value(f.raw)
		errs := validation.Validator{
			rules: rules
		}.validate(context.background(), validation.Input{
			data:   data
			target: validation.target(&f)
		}) or { return fail(err) }
		if errs.len > 0 {
			return invalid_errors(errs)
		}
		return no_content()
	}
	huge := '0.' + '5'.repeat(500_000)
	start := time.now()
	assert_invalid(post_json(h, '/', '{"amount": "${huge}", "raw": "${huge}"}'), 'amount')
	elapsed := time.since(start)
	assert elapsed < time.second, 'validating a huge decimal took ${elapsed}'
}

// Ported from the Go port's web/validate_query_test.go: query_into keeps
// a field's default when what the query sent fails an optional rule, and
// checks the rules against the defaults it keeps. V has no big integer
// field type and can't embed a pointer, so Go's big.Int case and its
// embedded *NestedEmbedPaging (embedded by value here) differ.

// form_json writes a bound form as Go's web.JSON writes a struct: fields
// by their input names, a Sometimes as its value, nil as null.
fn form_json[T](f &T) string {
	return shape_json(voidptr(f), validation.shape_of[T]())
}

fn shape_json(ptr voidptr, s &validation.Shape) string {
	match s.kind {
		.pointer, .option {
			target := s.deref(ptr)
			if isnil(target) {
				return 'null'
			}
			return shape_json(target, s.elem)
		}
		.sometimes {
			return shape_json(ptr, s.elem)
		}
		.list {
			mut items := []string{}
			for i in 0 .. s.list_len(ptr) {
				items << shape_json(s.list_at(ptr, i), s.elem)
			}
			return '[' + items.join(',') + ']'
		}
		.array {
			mut items := []string{}
			for i in 0 .. s.len {
				items << shape_json(validation.at(ptr, i * s.elem.size), s.elem)
			}
			return '[' + items.join(',') + ']'
		}
		.dict {
			mut items := []string{}
			for key in s.map_keys(ptr) {
				items << validation.to_json(key) + ':' + shape_json(s.map_at(ptr, key), s.elem)
			}
			return '{' + items.join(',') + '}'
		}
		.structure {
			mut items := []string{}
			for field in s.named {
				items << validation.to_json(field.name) + ':' +
					shape_json(validation.at(ptr, field.offset), field.shape)
			}
			return '{' + items.join(',') + '}'
		}
		else {
			return validation.to_json(s.read(ptr))
		}
	}
}

fn query_into_handler[T](defaults fn () T) Handler {
	return fn [defaults] [T](mut r Request) Response {
		mut form := defaults()
		r.query_into(mut form) or { return fail(err) }
		return Response{
			body: form_json(&form)
		}
	}
}

// query_ok sends a GET and checks for a 200 with the JSON want.
fn query_ok(h Handler, target string, want string) {
	res := get_query(h, target)
	assert res.status == 200, '${target}: ${res.body}'
	assert norm(res.body) == norm(want), target
}

// query_bad sends a GET and checks for a 400 with want at path.
fn query_bad(h Handler, target string, path string, want string) {
	res := get_query(h, target)
	assert res.status == 400, '${target}: ${res.body}'
	assert json_path(res, path) == norm(want), target
}

fn jan(day int) civil.Date {
	return civil.Date{
		year:  2026
		month: 1
		day:   day
	}
}

struct QueryBlankDefaultForm {
	mode   string
	status ?string
	role   validation.Sometimes[string]
	secret string
}

fn (f &QueryBlankDefaultForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.mode, rule.one_of('strict', 'relaxed')), rule.field(&f.secret,
		rule.when(f.mode == 'strict', rule.required)))
}

fn test_query_into_keeps_text_defaults_on_blanks_without_convert_empty_strings() {
	h := query_into_handler(fn () QueryBlankDefaultForm {
		return QueryBlankDefaultForm{
			mode:   'strict'
			status: 'active'
			role:   validation.Sometimes[string]{
				value:   'user'
				present: true
			}
		}
	})
	for target in ['/?mode=', '/?mode=%20%20', '/?mode=&secret='] {
		query_bad(h, target, 'errors.secret', '["The secret field is required."]')
	}
	query_ok(h, '/?mode=&status=&role=&secret=ok', '{"mode":"strict","status":"active","role":"user","secret":"ok"}')
	query_ok(h, '/?mode=relaxed&status=paused&role=admin', '{"mode":"relaxed","status":"paused","role":"admin","secret":""}')
}

struct QueryF32DecimalForm {
	step f32
	page int
}

fn (f &QueryF32DecimalForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.step, rule.decimal(1), rule.multiple_of(0.1)),
		rule.field(&f.page, rule.min(1)))
}

fn test_query_into_keeps_an_f32_defaults_precision_for_decimal() {
	h := query_into_handler(fn () QueryF32DecimalForm {
		return QueryF32DecimalForm{
			step: f32(0.1)
			page: 1
		}
	})
	query_ok(h, '/', '{"step":0.1,"page":1}')
	query_ok(h, '/?page=2', '{"step":0.1,"page":2}')
	query_ok(h, '/?step=0.25&page=3', '{"step":0.1,"page":3}')
	query_ok(h, '/?step=0.5&page=4', '{"step":0.5,"page":4}')
}

struct NestedQueryRangeDiff {
	min int
	max int
}

fn (r &NestedQueryRangeDiff) rules() validation.Rules {
	return validation.rules_for(r, rule.field(&r.max, rule.different(&r.min)))
}

struct NestedQueryRangeGte {
	min int
	max int
}

fn (r &NestedQueryRangeGte) rules() validation.Rules {
	return validation.rules_for(r, rule.field(&r.max, rule.gte(&r.min)))
}

struct NestedQuerySearch {
	range NestedQueryRangeDiff
	limit int
}

fn (s &NestedQuerySearch) rules() validation.Rules {
	return validation.rules_for(s, rule.field(&s.limit, rule.required, rule.different(&s.range.min)))
}

struct NestedQuerySearchGte {
	range NestedQueryRangeGte
}

struct NestedQueryPtrSearch {
	range ?&NestedQueryRangeGte
}

fn test_query_into_keeps_nested_struct_defaults_when_partly_sent() {
	diff := query_into_handler(fn () NestedQuerySearch {
		return NestedQuerySearch{
			range: NestedQueryRangeDiff{
				min: 10
				max: 20
			}
			limit: 5
		}
	})
	query_ok(diff, '/?range[max]=10&limit=5', '{"range":{"min":10,"max":20},"limit":5}')
	query_bad(diff, '/?range[max]=30&limit=10', 'errors.limit', '["The limit field and range.min must be different."]')
	gte := query_into_handler(fn () NestedQuerySearchGte {
		return NestedQuerySearchGte{
			range: NestedQueryRangeGte{
				min: 10
				max: 20
			}
		}
	})
	query_ok(gte, '/?range[max]=25', '{"range":{"min":10,"max":25}}')
	query_ok(gte, '/?range[max]=5', '{"range":{"min":10,"max":20}}')
	shared := &NestedQueryRangeGte{
		min: 10
		max: 20
	}
	ptr := query_into_handler(fn [shared] () NestedQueryPtrSearch {
		return NestedQueryPtrSearch{
			range: shared
		}
	})
	query_ok(ptr, '/?range[max]=25', '{"range":{"min":10,"max":25}}')
	query_ok(ptr, '/?range[max]=5', '{"range":{"min":10,"max":20}}')
	assert shared.min == 10 && shared.max == 20, 'the shared range changed to ${shared}'
}

struct NestedEmbedPaging {
	page     int
	per_page int
}

fn (p &NestedEmbedPaging) rules() validation.Rules {
	return validation.rules_for(p, rule.field(&p.page, rule.min(1), rule.max(100), rule.different(&p.per_page)),
		rule.field(&p.per_page, rule.min(1), rule.max(100)))
}

struct NestedEmbedFilter {
	NestedEmbedPaging
	sort string
}

struct NestedEmbedSearch {
	filter NestedEmbedFilter
}

fn test_query_into_keeps_embedded_struct_defaults() {
	h := query_into_handler(fn () NestedEmbedSearch {
		return NestedEmbedSearch{
			filter: NestedEmbedFilter{
				NestedEmbedPaging: NestedEmbedPaging{
					page:     1
					per_page: 20
				}
				sort:              'asc'
			}
		}
	})
	query_ok(h, '/?filter[page]=999999', '{"filter":{"page":1,"per_page":20,"sort":"asc"}}')
	query_ok(h, '/?filter[page]=20', '{"filter":{"page":1,"per_page":20,"sort":"asc"}}')
	query_ok(h, '/?filter[page]=5', '{"filter":{"page":5,"per_page":20,"sort":"asc"}}')
}

struct SometimesRangeForm {
	range validation.Sometimes[NestedQueryRangeDiff]
}

struct SometimesPtrRangeForm {
	range validation.Sometimes[?&NestedQueryRangeDiff]
}

fn sometimes_range_json(present bool, r NestedQueryRangeDiff) string {
	return '{"max":${r.max},"min":${r.min},"present":${present}}'
}

fn test_query_into_keeps_sometimes_struct_defaults() {
	val := fn (mut r Request) Response {
		mut f := SometimesRangeForm{
			range: validation.Sometimes[NestedQueryRangeDiff]{
				value:   NestedQueryRangeDiff{
					min: 50
					max: 100
				}
				present: true
			}
		}
		r.query_into(mut f) or { return fail(err) }
		return Response{
			body: sometimes_range_json(f.range.present, f.range.value)
		}
	}
	query_ok(val, '/?range[max]=50', '{"present":true,"min":50,"max":100}')
	query_ok(val, '/?range[max]=75', '{"present":true,"min":50,"max":75}')
	shared := &NestedQueryRangeDiff{
		min: 50
		max: 100
	}
	ptr := fn [shared] (mut r Request) Response {
		mut f := SometimesPtrRangeForm{
			range: validation.Sometimes[?&NestedQueryRangeDiff]{
				value:   shared
				present: true
			}
		}
		r.query_into(mut f) or { return fail(err) }
		value := f.range.value or { return Response{
			body: 'nil'
		} }
		return Response{
			body: sometimes_range_json(f.range.present, *value)
		}
	}
	query_ok(ptr, '/?range[max]=50', '{"present":true,"min":50,"max":100}')
	query_ok(ptr, '/?range[max]=75', '{"present":true,"min":50,"max":75}')
	assert shared.max == 100, 'the shared range changed to ${shared}'
	absent := fn (mut r Request) Response {
		mut f := SometimesRangeForm{
			range: validation.Sometimes[NestedQueryRangeDiff]{
				value: NestedQueryRangeDiff{
					min: 50
					max: 100
				}
			}
		}
		r.query_into(mut f) or { return fail(err) }
		return Response{
			body: sometimes_range_json(f.range.present, f.range.value)
		}
	}
	query_ok(absent, '/?range[max]=50', '{"present":true,"min":0,"max":50}')
}

struct QueryRequiredDateRange {
	start civil.Date
	end   civil.Date
}

fn (d &QueryRequiredDateRange) rules() validation.Rules {
	return validation.rules_for(d, rule.field(&d.start, rule.required), rule.field(&d.end,
		rule.required, rule.after_or_equal(&d.start)))
}

struct QueryDateRangeRequiredStart {
	start civil.Date
	end   civil.Date
}

fn (q &QueryDateRangeRequiredStart) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.start, rule.required), rule.field(&q.end,
		rule.after_or_equal(&q.start)))
}

struct QueryPtrNestedRequiredForm {
	page  int
	range ?&QueryRequiredDateRange
}

struct QueryPtrNestedPartialForm {
	page  int
	range ?&QueryDateRangeRequiredStart
}

struct QueryPtrNestedStrictParentForm {
	range ?&QueryRequiredDateRange
}

fn (f &QueryPtrNestedStrictParentForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field_named('range', rule.required))
}

fn test_query_into_allows_left_out_nested_pointer_defaults_with_required() {
	h := query_into_handler(fn () QueryPtrNestedRequiredForm {
		return QueryPtrNestedRequiredForm{
			page:  1
			range: &QueryRequiredDateRange{
				start: jan(1)
				end:   jan(31)
			}
		}
	})
	query_ok(h, '/', '{"page":1,"range":{"start":"2026-01-01","end":"2026-01-31"}}')
	query_ok(h, '/?page=2', '{"page":2,"range":{"start":"2026-01-01","end":"2026-01-31"}}')
	query_ok(h, '/?range[start]=2026-01-10&range[end]=2026-01-20', '{"page":1,"range":{"start":"2026-01-10","end":"2026-01-20"}}')
	query_ok(h, '/?range[start]=2026-01-10', '{"page":1,"range":{"start":"2026-01-01","end":"2026-01-31"}}')
	partial := query_into_handler(fn () QueryPtrNestedPartialForm {
		return QueryPtrNestedPartialForm{
			page:  1
			range: &QueryDateRangeRequiredStart{
				start: jan(1)
				end:   jan(31)
			}
		}
	})
	query_ok(partial, '/?range[start]=2026-01-10', '{"page":1,"range":{"start":"2026-01-10","end":"2026-01-31"}}')
	query_ok(partial, '/?range[start]=2026-02-10', '{"page":1,"range":{"start":"2026-01-01","end":"2026-01-31"}}')
	empty := query_into_handler(fn () QueryPtrNestedRequiredForm {
		return QueryPtrNestedRequiredForm{
			range: &QueryRequiredDateRange{}
		}
	})
	res := get_query(empty, '/')
	assert res.status == 200, res.body
	assert json_path(res, 'range') != 'null'
	strict := query_into_handler(fn () QueryPtrNestedStrictParentForm {
		return QueryPtrNestedStrictParentForm{
			range: &QueryRequiredDateRange{
				start: jan(1)
				end:   jan(31)
			}
		}
	})
	query_bad(strict, '/', 'errors.range', '["The range field is required."]')
	post := fn (mut r Request) Response {
		mut f := QueryPtrNestedRequiredForm{
			range: &QueryRequiredDateRange{
				start: jan(1)
				end:   jan(31)
			}
		}
		r.validate_into(mut f) or { return fail(err) }
		nil_range := if _ := f.range { false } else { true }
		return Response{
			body: '{"nil_range":${nil_range}}'
		}
	}
	got := post_json(post, '/', '{}')
	assert got.status == 200, got.body
	assert got.body == '{"nil_range":true}'
	assert_invalid(post_json(post, '/', '{"range": {"start": "2026-01-10"}}'), 'range.end')
}

struct QueryArrayRequiredStructForm {
	page   int
	ranges [2]QueryRequiredDateRange
	tags   [2]string
}

fn (f &QueryArrayRequiredStructForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.tags, rule.each(rule.required, rule.min(1))))
}

struct QueryArrayZeroElementForm {
	codes [2]int
}

fn (f &QueryArrayZeroElementForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.codes, rule.each(rule.min(1))))
}

struct QueryArrayStrictParentForm {
	ranges [2]QueryRequiredDateRange
}

fn (f &QueryArrayStrictParentForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.ranges, rule.required))
}

fn test_query_into_keeps_left_out_fixed_array_defaults() {
	h := fn (mut r Request) Response {
		mut f := QueryArrayRequiredStructForm{
			page:   1
			ranges: [QueryRequiredDateRange{
				start: jan(1)
				end:   jan(31)
			}, QueryRequiredDateRange{
				start: jan(1)
				end:   jan(31)
			}]!
			tags:   ['a', 'b']!
		}
		r.query_into(mut f) or { return fail(err) }
		return Response{
			body: '{"page":${f.page},"tags":["${f.tags[0]}","${f.tags[1]}"]}'
		}
	}
	query_ok(h, '/', '{"page":1,"tags":["a","b"]}')
	query_ok(h, '/?page=2', '{"page":2,"tags":["a","b"]}')
	zero_elem := query_into_handler(fn () QueryArrayZeroElementForm {
		return QueryArrayZeroElementForm{
			codes: [0, 5]!
		}
	})
	query_bad(zero_elem, '/', 'errors', '{"codes.0":["The codes.0 field must be at least 1."]}')
	unset := query_into_handler(fn () QueryArrayZeroElementForm {
		return QueryArrayZeroElementForm{}
	})
	query_ok(unset, '/', '{"codes":[0,0]}')
	strict := query_into_handler(fn () QueryArrayStrictParentForm {
		return QueryArrayStrictParentForm{
			ranges: [QueryRequiredDateRange{
				start: jan(1)
				end:   jan(31)
			}, QueryRequiredDateRange{
				start: jan(1)
				end:   jan(31)
			}]!
		}
	})
	query_bad(strict, '/', 'errors.ranges', '["The ranges field is required."]')
}

struct QueryArrayRange {
	min int
	max int
}

fn (rg &QueryArrayRange) rules() validation.Rules {
	return validation.rules_for(rg, rule.field(&rg.max, rule.different(&rg.min), rule.func(fn (_ context.Context, f validation.Field) ! {
		raw, ok := validation.child_of(f.input(), 'cap')
		if !ok {
			return
		}
		limit := validation.field_of(raw).number() or { return }
		if val := f.number() {
			if val > limit {
				return f.fail('The :attribute exceeds cap.')
			}
		}
	})))
}

struct QueryArrayStructForm {
	cap    int
	ranges [2]QueryArrayRange
}

struct QueryArrayPtrStructForm {
	cap    int
	ranges [2]?&QueryArrayRange
}

fn test_fixed_array_structs_clear_stale_defaults_and_validate_slots_left_out() {
	val := query_into_handler(fn () QueryArrayStructForm {
		return QueryArrayStructForm{
			cap:    200
			ranges: [QueryArrayRange{
				min: 50
				max: 100
			}, QueryArrayRange{
				min: 60
				max: 120
			}]!
		}
	})
	cleared := '{"cap":200,"ranges":[{"min":0,"max":50},{"min":0,"max":0}]}'
	kept := '{"cap":200,"ranges":[{"min":50,"max":100},{"min":60,"max":120}]}'
	query_ok(val, '/?ranges[0][max]=50', cleared)
	query_ok(val, '/?ranges[1][max]=50', cleared)
	query_ok(val, '/?ranges[0][min]=30&ranges[0][max]=30', kept)
	query_ok(val, '/?cap=10', kept)
	query_ok(val, '/?cap=150', '{"cap":150,"ranges":[{"min":50,"max":100},{"min":60,"max":120}]}')
	shared0 := &QueryArrayRange{
		min: 50
		max: 100
	}
	shared1 := &QueryArrayRange{
		min: 60
		max: 120
	}
	ptr := query_into_handler(fn [shared0, shared1] () QueryArrayPtrStructForm {
		return QueryArrayPtrStructForm{
			cap:    200
			ranges: [?&QueryArrayRange(shared0), ?&QueryArrayRange(shared1)]!
		}
	})
	query_ok(ptr, '/?ranges[0][max]=50', '{"cap":200,"ranges":[{"min":0,"max":50},null]}')
	query_ok(ptr, '/?ranges[1][max]=50', '{"cap":200,"ranges":[{"min":0,"max":50},null]}')
	query_ok(ptr, '/?cap=10', kept)
	assert shared0.min == 50 && shared0.max == 100 && shared1.min == 60 && shared1.max == 120
}

// The second half of Go's validate_query_test.go: rules are checked
// against the defaults query_into keeps.

struct PaginatedStrictQuery {
	limit  int
	offset int
}

fn (q &PaginatedStrictQuery) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.limit, rule.max(100)), rule.field(&q.offset,
		rule.required, rule.lte(&q.limit)))
}

struct PaginatedOptionalQuery {
	limit  int
	offset int
}

fn (q &PaginatedOptionalQuery) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.limit, rule.max(100)), rule.field(&q.offset,
		rule.lte(&q.limit)))
}

struct StrictModeQuery {
	mode string
	q    string
}

fn (q &StrictModeQuery) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.mode, rule.one_of('strict', 'relaxed')), rule.field(&q.q,
		rule.when(q.mode == 'strict', rule.required)))
}

struct NestedQueryFilter {
	kind  string
	token string
}

fn (f &NestedQueryFilter) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.kind, rule.one_of('public', 'private')),
		rule.field(&f.token, rule.when(f.kind == 'private', rule.required)))
}

struct NestedFilterQuery {
	filter NestedQueryFilter
}

fn test_query_into_stops_cross_field_and_conditional_fallback_bypasses() {
	strict := query_into_handler(fn () PaginatedStrictQuery {
		return PaginatedStrictQuery{
			limit: 10
		}
	})
	query_bad(strict, '/?limit=999999&offset=500', 'errors', '{"offset":["The offset field must be less than or equal to 10."]}')
	query_ok(strict, '/?limit=999999&offset=5', '{"limit":10,"offset":5}')
	query_ok(strict, '/?limit=50&offset=25', '{"limit":50,"offset":25}')
	optional := query_into_handler(fn () PaginatedOptionalQuery {
		return PaginatedOptionalQuery{
			limit: 10
		}
	})
	query_ok(optional, '/?limit=999999&offset=500', '{"limit":10,"offset":0}')
	mode := query_into_handler(fn () StrictModeQuery {
		return StrictModeQuery{
			mode: 'strict'
		}
	})
	query_bad(mode, '/?mode=bogus', 'errors.q', '["The q field is required."]')
	query_ok(mode, '/?mode=bogus&q=hello', '{"mode":"strict","q":"hello"}')
	nested := query_into_handler(fn () NestedFilterQuery {
		return NestedFilterQuery{
			filter: NestedQueryFilter{
				kind: 'private'
			}
		}
	})
	query_bad(nested, '/?filter[kind]=bogus', 'errors', '{"filter.kind":["The selected filter.kind is invalid."]}')
}

struct DiffQueryStrict {
	limit  int
	offset int
}

fn (q &DiffQueryStrict) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.limit, rule.max(100)), rule.field(&q.offset,
		rule.required, rule.different(&q.limit)))
}

struct DiffQueryOptional {
	limit  int
	offset int
}

fn (q &DiffQueryOptional) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.limit, rule.max(100)), rule.field(&q.offset,
		rule.different(&q.limit)))
}

fn test_query_into_checks_different_against_restored_and_left_out_defaults() {
	strict := through(query_into_handler(fn () DiffQueryStrict {
		return DiffQueryStrict{
			limit: 10
		}
	}), [Middleware(ConvertEmptyStringsForTest{})])
	for target in ['/?limit=999999&offset=10', '/?offset=10', '/?limit=&offset=10'] {
		query_bad(strict, target, 'errors.offset', '["The offset field and limit must be different."]')
	}
	query_ok(strict, '/?limit=999999&offset=20', '{"limit":10,"offset":20}')
	optional := query_into_handler(fn () DiffQueryOptional {
		return DiffQueryOptional{
			limit: 10
		}
	})
	query_ok(optional, '/?limit=999999&offset=10', '{"limit":10,"offset":0}')
}

struct QueryDateRange {
	start civil.Date
	end   civil.Date
	page  int
}

fn (q &QueryDateRange) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.end, rule.after_or_equal(&q.start)), rule.field(&q.page,
		rule.min(1)))
}

struct QueryDiffOnDefault {
	limit  int
	offset int
}

fn (q &QueryDiffOnDefault) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.limit, rule.max(100), rule.different(&q.offset)))
}

struct QueryDiffOnDefaultStrict {
	limit  int
	offset int
}

fn (q &QueryDiffOnDefaultStrict) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.limit, rule.max(100), rule.different(&q.offset)),
		rule.field(&q.offset, rule.required))
}

struct QueryModeLimit {
	mode  string
	limit int
}

fn (q &QueryModeLimit) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.mode, rule.one_of('relaxed', 'strict')), rule.field(&q.limit,
		rule.when(q.mode == 'strict', rule.max(10))))
}

struct QuerySometimesDateRange {
	start civil.Date
	end   validation.Sometimes[civil.Date]
}

fn (q &QuerySometimesDateRange) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.end, rule.after_or_equal(&q.start)))
}

fn test_query_into_checks_cross_field_rules_on_left_out_fields_with_defaults() {
	dates := through(query_into_handler(fn () QueryDateRange {
		return QueryDateRange{
			start: jan(1)
			end:   jan(31)
			page:  1
		}
	}), [Middleware(ConvertEmptyStringsForTest{})])
	query_ok(dates, '/', '{"start":"2026-01-01","end":"2026-01-31","page":1}')
	query_ok(dates, '/?start=2026-01-10', '{"start":"2026-01-10","end":"2026-01-31","page":1}')
	query_ok(dates, '/?start=2099-01-01&page=3', '{"start":"2026-01-01","end":"2026-01-31","page":3}')
	for target in ['/?start=2099-01-01&end=2026-01-15', '/?start=2099-01-01&end=bad',
		'/?start=2099-01-01&end='] {
		query_ok(dates, target, '{"start":"2026-01-01","end":"2026-01-31","page":1}')
	}
	query_ok(dates, '/?start=2026-01-10&end=2026-01-05', '{"start":"2026-01-10","end":"2026-01-31","page":1}')
	strict := query_into_handler(fn () QueryDateRangeRequiredStart {
		return QueryDateRangeRequiredStart{
			start: jan(1)
			end:   jan(31)
		}
	})
	query_bad(strict, '/?start=2099-01-01', 'errors.end', '["The end field must be a date after or equal to start."]')
	query_bad(strict, '/?start=2099-01-01&end=2026-01-15', 'errors.end', '["The end field must be a date after or equal to start."]')
	query_bad(strict, '/', 'errors.start', '["The start field is required."]')
	query_ok(strict, '/?start=2026-01-10', '{"start":"2026-01-10","end":"2026-01-31"}')
	numbers := query_into_handler(fn () NestedQueryRangeGte {
		return NestedQueryRangeGte{
			min: 10
			max: 20
		}
	})
	query_ok(numbers, '/?min=15', '{"min":15,"max":20}')
	query_ok(numbers, '/?min=30', '{"min":10,"max":20}')
	query_ok(numbers, '/?min=30&max=15', '{"min":10,"max":20}')
	zero_min := query_into_handler(fn () NestedQueryRangeGte {
		return NestedQueryRangeGte{
			max: 20
		}
	})
	query_ok(zero_min, '/', '{"min":0,"max":20}')
	query_ok(zero_min, '/?min=30', '{"min":0,"max":20}')
	diff := query_into_handler(fn () QueryDiffOnDefault {
		return QueryDiffOnDefault{
			limit: 10
		}
	})
	query_ok(diff, '/', '{"limit":10,"offset":0}')
	query_ok(diff, '/?offset=5', '{"limit":10,"offset":5}')
	query_ok(diff, '/?offset=10', '{"limit":10,"offset":0}')
	query_ok(diff, '/?limit=999&offset=10', '{"limit":10,"offset":0}')
	diff_strict := query_into_handler(fn () QueryDiffOnDefaultStrict {
		return QueryDiffOnDefaultStrict{
			limit: 10
		}
	})
	query_bad(diff_strict, '/?offset=10', 'errors.limit', '["The limit field and offset must be different."]')
	query_bad(diff_strict, '/?limit=999&offset=10', 'errors.limit', '["The limit field and offset must be different."]')
	nested := query_into_handler(fn () NestedQuerySearchGte {
		return NestedQuerySearchGte{
			range: NestedQueryRangeGte{
				min: 10
				max: 20
			}
		}
	})
	query_ok(nested, '/?range[min]=30', '{"range":{"min":10,"max":20}}')
	query_ok(nested, '/?range[min]=15', '{"range":{"min":15,"max":20}}')
	when := query_into_handler(fn () QueryModeLimit {
		return QueryModeLimit{
			mode:  'relaxed'
			limit: 50
		}
	})
	query_ok(when, '/?mode=strict', '{"mode":"relaxed","limit":50}')
	query_ok(when, '/?mode=strict&limit=5', '{"mode":"strict","limit":5}')
	sometimes := fn (mut r Request) Response {
		mut q := QuerySometimesDateRange{
			start: jan(1)
			end:   validation.Sometimes[civil.Date]{
				value:   jan(31)
				present: true
			}
		}
		r.query_into(mut q) or { return fail(err) }
		return Response{
			body: '{"end":"${q.end.value}","present":${q.end.present},"start":"${q.start}"}'
		}
	}
	query_ok(sometimes, '/?start=2099-01-01', '{"start":"2026-01-01","end":"2026-01-31","present":true}')
	query_ok(sometimes, '/?start=2026-01-10', '{"start":"2026-01-10","end":"2026-01-31","present":true}')
}

struct QueryDefaultSliceMapForm {
	tags    []string
	ptr_tag ?[]string                               @[json: 'ptr_tags']
	opt_tag validation.Sometimes[[]string]          @[json: 'opt_tags']
	meta    map[string]string
	ptr_map ?map[string]string                      @[json: 'ptr_meta']
	opt_map validation.Sometimes[map[string]string] @[json: 'opt_meta']
	scores  []int
	limits  map[string]int
	matrix  [][]int
	groups  map[string][]string
	ban     string
	cap     int
	mode    string
	page    int
}

fn (f &QueryDefaultSliceMapForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.tags, rule.each(rule.required, rule.different(&f.ban)),
		rule.when(f.mode == 'strict', rule.each(rule.one_of('only')))), rule.field_named('ptr_tags',
		rule.each(rule.different(&f.ban))), rule.field(&f.opt_tag, rule.each(rule.different(&f.ban))),
		rule.field(&f.meta, rule.each(rule.required, rule.different(&f.ban)), rule.when(f.mode == 'strict_map',
		rule.each(rule.one_of('only')))), rule.field_named('ptr_meta', rule.each(rule.different(&f.ban))),
		rule.field(&f.opt_map, rule.each(rule.different(&f.ban))), rule.field(&f.scores,
		rule.each(rule.lte(&f.cap))), rule.field(&f.limits, rule.each(rule.lte(&f.cap))),
		rule.field(&f.matrix, rule.each(rule.each(rule.lte(&f.cap)))), rule.field(&f.groups,
		rule.each(rule.each(rule.different(&f.ban)))), rule.field(&f.page, rule.min(1)))
}

struct QueryStrictSliceMapForm {
	tags []string
	meta map[string]string
	ban  string
}

fn (f &QueryStrictSliceMapForm) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.tags, rule.required, rule.each(rule.different(&f.ban))),
		rule.field(&f.meta, rule.required, rule.each(rule.different(&f.ban))))
}

fn slice_map_json(ban string, cap int, mode string, page int) string {
	return '{"tags":["alpha","beta"],"meta":{"k1":"m_alpha"},"ban":"${ban}","cap":${cap},"mode":"${mode}","page":${page}}'
}

fn test_query_into_checks_each_rules_on_left_out_default_lists_and_maps() {
	h := fn (mut r Request) Response {
		mut f := QueryDefaultSliceMapForm{
			tags:    ['alpha', 'beta']
			ptr_tag: ['ptr_a']
			opt_tag: validation.Sometimes[[]string]{
				value:   ['opt_a']
				present: true
			}
			meta:    {
				'k1': 'm_alpha'
			}
			ptr_map: {
				'pk': 'pm_a'
			}
			opt_map: validation.Sometimes[map[string]string]{
				value:   {
					'ok': 'om_a'
				}
				present: true
			}
			scores:  [10, 30]
			limits:  {
				'max': 40
			}
			matrix:  [[5, 25], [50]]
			groups:  {
				'eng': ['go', 'rust']
			}
			ban:     'none'
			cap:     100
			mode:    'open'
			page:    1
		}
		r.query_into(mut f) or { return fail(err) }
		return Response{
			body: '{"ban":"${f.ban}","cap":${f.cap},"meta":{"k1":"${f.meta['k1'] or { '' }}"},"mode":"${f.mode}","page":${f.page},"tags":${validation.to_json(f.tags.map(validation.Value(it)))}}'
		}
	}
	query_ok(h, '/', slice_map_json('none', 100, 'open', 1))
	for banned in ['alpha', 'ptr_a', 'opt_a', 'm_alpha', 'pm_a', 'om_a', 'rust'] {
		query_ok(h, '/?ban=${banned}&page=3', slice_map_json('none', 100, 'open', 3))
	}
	query_ok(h, '/?ban=gamma&page=2', slice_map_json('gamma', 100, 'open', 2))
	for low_cap in ['20', '35', '45'] {
		query_ok(h, '/?cap=${low_cap}&page=4', slice_map_json('none', 100, 'open', 4))
	}
	query_ok(h, '/?cap=60&page=4', slice_map_json('none', 60, 'open', 4))
	for target in ['/?mode=strict', '/?mode=strict_map', '/?tags[]='] {
		query_ok(h, target, slice_map_json('none', 100, 'open', 1))
	}
	strict := query_into_handler(fn () QueryStrictSliceMapForm {
		return QueryStrictSliceMapForm{
			tags: ['alpha']
			meta: {
				'k': 'v'
			}
		}
	})
	res := get_query(strict, '/')
	assert res.status == 400, res.body
	assert json_path(res, 'errors.tags') == norm('["The tags field is required."]')
	assert json_path(res, 'errors.meta') == norm('["The meta field is required."]')
}

struct QueryBlankSiblingSame {
	primary   string
	secondary string
	page      int
}

fn (f &QueryBlankSiblingSame) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.primary, rule.same(&f.secondary)))
}

struct QueryBlankSiblingDates {
	start string
	end   string
	page  int
}

fn (f &QueryBlankSiblingDates) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.start, rule.before_or_equal(&f.end)))
}

fn test_query_into_catches_a_blank_sibling_without_convert_empty_strings() {
	same := query_into_handler(fn () QueryBlankSiblingSame {
		return QueryBlankSiblingSame{
			primary:   'alpha'
			secondary: 'alpha'
			page:      1
		}
	})
	query_ok(same, '/?secondary=&page=3', '{"primary":"alpha","secondary":"alpha","page":3}')
	same_zero := query_into_handler(fn () QueryBlankSiblingSame {
		return QueryBlankSiblingSame{
			primary: 'alpha'
			page:    1
		}
	})
	query_ok(same_zero, '/', '{"primary":"alpha","secondary":"","page":1}')
	dates := query_into_handler(fn () QueryBlankSiblingDates {
		return QueryBlankSiblingDates{
			start: '2026-01-01'
			end:   '2026-01-31'
			page:  1
		}
	})
	query_ok(dates, '/?end=&page=2', '{"start":"2026-01-01","end":"2026-01-31","page":2}')
}

struct ModeConditionalRequiredQuery {
	mode  string
	token string
}

fn (q &ModeConditionalRequiredQuery) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.mode, rule.one_of('strict', 'relaxed')), rule.field(&q.token,
		rule.required, rule.when(q.mode != 'relaxed', rule.min(10))))
}

struct BoundedPaginatedStrictQuery {
	limit  int
	offset int
}

fn (q &BoundedPaginatedStrictQuery) rules() validation.Rules {
	return validation.rules_for(q, rule.field(&q.limit, rule.min(1), rule.max(100)), rule.field(&q.offset,
		rule.required, rule.min(0), rule.lte(&q.limit)))
}

fn test_query_into_keeps_a_valid_required_sibling_when_an_optional_one_fails() {
	strict := query_into_handler(fn () BoundedPaginatedStrictQuery {
		return BoundedPaginatedStrictQuery{
			limit: 10
		}
	})
	for target in ['/?limit=abc&offset=5', '/?limit=0&offset=5', '/?limit=999999&offset=5'] {
		query_ok(strict, target, '{"limit":10,"offset":5}')
	}
	for target in ['/?limit=abc&offset=50', '/?limit=0&offset=50'] {
		query_bad(strict, target, 'errors', '{"offset":["The offset field must be less than or equal to 10."]}')
	}
	mode := query_into_handler(fn () ModeConditionalRequiredQuery {
		return ModeConditionalRequiredQuery{
			mode: 'relaxed'
		}
	})
	query_ok(mode, '/?mode=bogus&token=abc', '{"mode":"relaxed","token":"abc"}')
}

// Ported from the Go port's web/validate_schema_test.go: every rules and
// authorize method a form holds runs. V can't recover from a panic, can't
// embed an interface in a struct and checks a form's field types when it
// compiles, so Go's panic, interface and reflection cases are left out.

fn send_headers(h Handler, target string, body string, headers map[string]string) Response {
	mut r := new_request('POST', target)
	r.header.add_custom('Accept', 'application/json') or { panic(err) }
	r.header.add_custom('Content-Type', 'application/json') or { panic(err) }
	for key, value in headers {
		r.header.add_custom(key, value) or { panic(err) }
	}
	r.body = body
	res := respond(h, mut r)
	r.finish()
	return res
}

struct RequestAwareItem {
	sku      string
	quantity int
}

fn (i &RequestAwareItem) request_rules(mut r Request) !validation.Rules {
	if r.query_value('item-err') != '' {
		return error('inventory service down')
	}
	max_qty := if r.header_value('X-VIP') == '1' { 50 } else { 5 }
	return validation.rules_for(i, rule.field(&i.sku, rule.required), rule.field(&i.quantity,
		rule.min(1), rule.max(max_qty)))
}

struct RequestAwareMeta {
	source string
}

fn (m &RequestAwareMeta) request_rules(mut r Request) !validation.Rules {
	mut allowed := ['web', 'mobile']
	if r.header_value('X-Internal') == '1' {
		allowed << 'cli'
	}
	return validation.rules_for(m, rule.field(&m.source, rule.required, rule.one_of(...allowed)))
}

struct RequestAwareOrder {
	RequestAwareMeta
	items []RequestAwareItem
}

fn test_nested_and_embedded_request_rules_run() {
	h := validate_handler[RequestAwareOrder]()
	body := '{"source": "cli", "items": [{"sku": "A1", "quantity": 10}]}'
	res := post_json(h, '/', body)
	assert res.status == 422
	assert json_path(res, 'errors') == norm('{"source":["The selected source is invalid."],"items.0.quantity":["The items.0.quantity field must not be greater than 5."]}')
	ok := send_headers(h, '/', body, {
		'X-VIP':      '1'
		'X-Internal': '1'
	})
	assert ok.status == 204, ok.body
	down := post_json(h, '/?item-err=1', '{"source": "web", "items": [{"sku": "A1", "quantity": 1}]}')
	assert down.status == 500, down.body
}

struct AuthCalls {
mut:
	a int
	b int
}

const auth_calls = &AuthCalls{}

struct AuthMixinA {}

fn (_ AuthMixinA) authorize(mut r Request) ! {
	mut calls := unsafe { auth_calls }
	calls.a++
	if r.header_value('X-Auth-A') != 'ok' {
		return HttpError{
			status:  403
			message: 'missing A'
		}
	}
}

struct AuthMixinB {}

fn (_ AuthMixinB) authorize(mut r Request) ! {
	mut calls := unsafe { auth_calls }
	calls.b++
	if r.header_value('X-Auth-B') != 'ok' {
		return HttpError{
			status:  403
			message: 'missing B'
		}
	}
}

struct FormWithEmbeddedAuth {
	AuthMixinA
	name string
}

struct FormWithTwoEmbeddedAuths {
	AuthMixinA
	AuthMixinB
	name string
}

fn reset_auth_calls() {
	mut calls := unsafe { auth_calls }
	calls.a = 0
	calls.b = 0
}

fn test_an_embedded_authorize_runs_once() {
	one := validate_handler[FormWithEmbeddedAuth]()
	reset_auth_calls()
	assert post_json(one, '/', '{"name": "ok"}').status == 403
	assert auth_calls.a == 1
	reset_auth_calls()
	assert send_headers(one, '/', '{"name": "ok"}', {
		'X-Auth-A': 'ok'
	}).status == 204
	assert auth_calls.a == 1
	two := validate_handler[FormWithTwoEmbeddedAuths]()
	reset_auth_calls()
	assert send_headers(two, '/', '{}', {
		'X-Auth-A': 'ok'
	}).status == 403
	assert auth_calls.a == 1 && auth_calls.b == 1, '${auth_calls.a} ${auth_calls.b}'
}

interface Labeler {
	label() string
}

struct LabelStub {
	text string
}

fn (s LabelStub) label() string {
	return s.text
}

struct IgnoredFieldsForm {
	actor   Labeler @[json: '-']
	on_save fn () int @[skip]
	title   string
}

fn test_ignored_fields_keep_their_values() {
	h := fn (mut r Request) Response {
		mut form := IgnoredFieldsForm{
			actor:   LabelStub{'alice'}
			on_save: fn () int {
				return 7
			}
		}
		r.validate_into(mut form) or { return fail(err) }
		return Response{
			body: '${form.actor.label()} ${form.on_save()} ${form.title}'
		}
	}
	res := post_json(h, '/', '{"title": "ok", "actor": "bob"}')
	assert res.status == 200, res.body
	assert res.body == 'alice 7 ok'
}

fn test_bind_fills_a_map_of_values() {
	h := fn (mut r Request) Response {
		got := r.bind[map[string]validation.Value]() or { return fail(err) }
		return Response{
			body: validation.to_json(validation.Value(got))
		}
	}
	res := post_json(h, '/', '{"k": "v"}')
	assert res.status == 200, res.body
	assert res.body == '{"k":"v"}'
}

// Ported from the Go port's TestDeeplyNestedBracketKeysAreDropped: a
// multipart form keeps text fields and files up to 64 bracket levels.
fn test_multipart_fields_and_files_nested_too_deep_are_dropped() {
	h := fn (mut r Request) Response {
		r.parse_input() or { return fail(err) }
		mut names := r.data().keys()
		names.sort()
		mut files := r.input.files.keys()
		files.sort()
		return Response{
			body: '${names.join(',')} ${files.join(',')}'
		}
	}
	res := upload(h, '/', [['ok' + '[a]'.repeat(64), '1'], ['deep' + '[a]'.repeat(65), '1'],
		['name', 'Taylor']], [TestFile{
		field:   'file_ok' + '[a]'.repeat(64)
		name:    'ok.txt'
		content: 'ok'
	}, TestFile{
		field:   'file_deep' + '[a]'.repeat(65)
		name:    'deep.txt'
		content: 'deep'
	}])
	assert res.status == 200, res.body
	assert res.body == 'name,ok /file_ok' + '/a'.repeat(64)
}
