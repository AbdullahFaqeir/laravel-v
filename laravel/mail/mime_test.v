// Email.mime and the attachments it reads, as the Go port's
// mail/email_test.go checks them.
module mail

import context
import encoding.base64
import os
import rand
import laravel.config
import laravel.mime

// MapFiles is files in memory, as Go's fstest.MapFS.
struct MapFiles {
	files map[string]string
}

fn (m MapFiles) read_file(_ context.Context, path string, limit i64) ![]u8 {
	data := m.files[path] or { return error('open ${path}: file does not exist') }
	if i64(data.len) > limit + 1 {
		return data[..limit + 1].bytes()
	}
	return data.bytes()
}

// MimeOutbox keeps what it sends.
@[heap]
struct MimeOutbox {
mut:
	sent []&Email
}

fn (mut o MimeOutbox) send(_ context.Context, email &Email) ! {
	o.sent << email
}

// ReadPart is a MIME part as a mail client reads it.
struct ReadPart {
	content_type string
	disposition  string
	content_id   string
	body         string
	parts        []ReadPart
}

fn first(header map[string][]string, name string) string {
	values := header[name] or { return '' }
	return if values.len > 0 { values[0] } else { '' }
}

fn read_part(header map[string][]string, body string) ReadPart {
	media_type, params := mime.parse_media_type(first(header, 'Content-Type')) or {
		panic('${err}: ${header}')
	}
	if media_type.starts_with('multipart/') {
		mut r := mime.new_multipart_reader(body, params['boundary'])
		mut parts := []ReadPart{}
		for {
			child, more := r.next_part() or { panic(err) }
			if !more {
				break
			}
			raw := child.read_all() or { panic(err) }
			parts << decode_part(child.header, raw)
		}
		return ReadPart{
			content_type: media_type
			disposition:  first(header, 'Content-Disposition')
			content_id:   first(header, 'Content-Id')
			parts:        parts
		}
	}
	return ReadPart{
		content_type: media_type
		disposition:  first(header, 'Content-Disposition')
		content_id:   first(header, 'Content-Id')
		body:         body
	}
}

fn decode_part(header map[string][]string, raw string) ReadPart {
	p := read_part(header, raw)
	if p.parts.len > 0 || p.content_type.starts_with('multipart/') {
		return p
	}
	if first(header, 'Content-Transfer-Encoding') == 'base64' {
		return ReadPart{
			...p
			body: base64.decode(p.body.replace('\r', '').replace('\n', '')).bytestr()
		}
	}
	return p
}

// read_message splits a message into its headers and body, as Go's
// net/mail.ReadMessage does for unfolded headers.
fn read_message(raw string) (map[string][]string, string) {
	head := raw.all_before('\r\n\r\n')
	body := raw.all_after('\r\n\r\n')
	mut header := map[string][]string{}
	for line in head.split('\r\n') {
		name := line.all_before(':')
		header[name] << line.all_after(': ')
	}
	return header, body
}

fn temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'mail-${name}-${rand.ulid()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn test_mime_holds_the_bodies_attachments_and_inline_images() {
	base := temp_dir('mime')
	defer {
		os.rmdir_all(base) or {}
	}
	os.write_file(os.join_path(base, 'terms.pdf'), '%PDF terms') or { panic(err) }
	disk := MapFiles{
		files: {
			'invoices/1234.pdf': '%PDF invoice'
			'logo.png':          'PNG'
		}
	}
	mut outbox := &MimeOutbox{}
	mailers, _ := new(
		config:     &config.Config{}
		transports: {
			'log': Transport(outbox)
		}
		base_path:  base
	)
	email := mailers.mailer().to(Address{
		name:  'Taylor Otwell'
		email: 'taylor@laravel.com'
	}).bcc(Address{
		email: 'audit@acme.test'
	}).render(context.background(), Message{
		subject:     'Invoice ✓'
		html:        '<p>Thanks</p><img src="cid:logo" alt="Acme">'
		headers:     {
			'List-Unsubscribe': '<https://acme.test/unsubscribe>'
		}
		attachments: [attach_data('a,b'.bytes(), 'report.csv'), attach_file('terms.pdf'),
			attach_files(disk, 'invoices/1234.pdf').as('Invoice.pdf')]
		inline:      {
			'logo': attach_files(disk, 'logo.png')
		}
	})!
	raw := email.mime(context.background())!.bytestr()

	header, body := read_message(raw)
	assert first(header, 'Subject') == '=?utf-8?q?Invoice_=E2=9C=93?='
	assert first(header, 'To') == '"Taylor Otwell" <taylor@laravel.com>'
	assert 'Bcc' !in header && !raw.contains('audit@acme.test'), 'the message shows its blind carbon copy recipient'
	assert first(header, 'List-Unsubscribe') == '<https://acme.test/unsubscribe>'
	assert first(header, 'Message-ID') == '<' + email.id + '@example.com>'
	assert first(header, 'MIME-Version') == '1.0'
	assert first(header, 'Date').len == 'Mon, 02 Jan 2006 15:04:05 -0700'.len

	mixed := read_part(header, body)
	assert mixed.content_type == 'multipart/mixed' && mixed.parts.len == 4
	related := mixed.parts[0]
	assert related.content_type == 'multipart/related' && related.parts.len == 2
	alternative := related.parts[0]
	logo := related.parts[1]
	assert alternative.content_type == 'multipart/alternative'
	assert alternative.parts[0].body == 'Thanks\r\n\r\nAcme'
	assert alternative.parts[1].body == '<p>Thanks</p><img src="cid:logo" alt="Acme">'
	assert logo.content_id == '<logo>' && logo.body == 'PNG' && logo.disposition.starts_with('inline')

	want := [['report.csv', 'text/csv', 'a,b'], ['terms.pdf', 'application/pdf', '%PDF terms'],
		['Invoice.pdf', 'application/pdf', '%PDF invoice']]
	for i, file in mixed.parts[1..] {
		_, params := mime.parse_media_type(file.disposition)!
		assert params['filename'] == want[i][0] && file.content_type == want[i][1]
			&& file.body == want[i][2], 'attachment ${i} is ${params} ${file.content_type} ${file.body}'
	}
}

fn test_a_missing_attachment_fails_the_send() {
	mut outbox := &MimeOutbox{}
	mailers, _ := new(
		config:     &config.Config{}
		transports: {
			'log': Transport(outbox)
		}
	)
	email := mailers.mailer().to(Address{
		email: 'taylor@laravel.com'
	}).render(context.background(), Message{
		text:        'Hi'
		attachments: [attach_files(MapFiles{}, 'gone.pdf')]
	})!
	email.mime(context.background()) or {
		assert err.msg().contains("couldn't read the attachment gone.pdf"), err.msg()
		return
	}
	assert false, 'mime read an attachment that is gone'
}

fn test_an_email_round_trips_through_json() {
	base := temp_dir('json')
	defer {
		os.rmdir_all(base) or {}
	}
	os.write_file(os.join_path(base, 'terms.pdf'), '%PDF terms') or { panic(err) }
	s3 := MapFiles{
		files: {
			'contracts/8f3a.pdf': '%PDF contract'
			'logo.png':           'PNG'
		}
	}
	mut outbox := &MimeOutbox{}
	opener := fn [s3] (disk string) !Files {
		if disk != 's3' {
			return error('no disk ${disk}')
		}
		return Files(s3)
	}
	mailers, _ := new(
		config:     &config.Config{}
		transports: {
			'log': Transport(outbox)
		}
		base_path:  base
		disks:      opener
	)
	rendered := mailers.mailer().to(Address{
		name:  'Taylor'
		email: 'taylor@laravel.com'
	}).bcc(Address{
		email: 'audit@acme.test'
	}).render(context.background(), Message{
		subject:     'Your contract'
		html:        '<p>Signed</p><img src="cid:logo" alt="">'
		headers:     {
			'List-Unsubscribe': '<https://acme.test/unsubscribe>'
		}
		tags:        {
			'category': 'contracts'
		}
		attachments: [attach_data('a,b'.bytes(), 'report.csv'), attach_file('terms.pdf'),
			attach_disk('s3', 'contracts/8f3a.pdf').as('Contract.pdf'),
			attach_url('https://acme.test/guide.pdf')]
		inline:      {
			'logo': attach_disk('s3', 'logo.png')
		}
	})!

	encoded := encode_email(rendered)!
	assert !encoded.contains(base64.encode_str('%PDF contract')) && !encoded.contains('%PDF terms'), 'the encoded email holds a file\'s contents in place of its path:\n${encoded}'
	decoded := decode_email(encoded)!
	mailers.mailer().send_email(context.background(), decoded)!

	sent := outbox.sent[0]
	assert sent.id == rendered.id && sent.from == rendered.from && sent.to == rendered.to
		&& sent.bcc == rendered.bcc && sent.subject == rendered.subject
		&& sent.html == rendered.html && sent.text == rendered.text
		&& sent.headers == rendered.headers && sent.tags == rendered.tags
	assert sent.attachments.len == rendered.attachments.len
	for i, a in sent.attachments {
		b := rendered.attachments[i]
		assert a.name() == b.name() && a.content_type() == b.content_type()
			&& a.content_id() == b.content_id() && a.url() == b.url()
	}
	for i, want in ['a,b', '%PDF terms', '%PDF contract'] {
		data := sent.attachments[i].read(context.background())!
		assert data.bytestr() == want, 'attachment ${i}'
	}
	sent.mime(context.background()) or {
		assert err.msg().contains('guide.pdf'), err.msg()
		return
	}
	assert false, 'mime should try to download the URL attachment'
}

fn test_a_files_attachment_doesnt_encode() {
	mut outbox := &MimeOutbox{}
	mailers, _ := new(
		config:     &config.Config{}
		transports: {
			'log': Transport(outbox)
		}
	)
	email := mailers.mailer().to(Address{
		email: 'taylor@laravel.com'
	}).render(context.background(), Message{
		text:        'Hi'
		attachments: [attach_files(MapFiles{
			files: {
				'a.pdf': 'PDF'
			}
		}, 'a.pdf')]
	})!
	encode_email(email) or {
		assert err.msg().contains('attach it with attach_disk, attach_file or attach_data'), err.msg()
		return
	}
	assert false, 'an email with a Files attachment encoded'
}

fn test_a_disk_attachment_fails_without_its_disk() {
	mut outbox := &MimeOutbox{}
	mailers, _ := new(
		config:     &config.Config{}
		transports: {
			'log': Transport(outbox)
		}
	)
	mailers.mailer().to(Address{
		email: 'taylor@laravel.com'
	}).render(context.background(), Message{
		text:        'Hi'
		attachments: [attach_disk('s3', 'a.pdf')]
	}) or {
		assert err.msg().contains('the attachment a.pdf is on the disk s3'), err.msg()
		return
	}
	assert false, 'an email rendered with a disk attachment and no disks'
}

// A text body is quoted-printable, with long lines broken softly; an
// email with only HTML has a single part.
fn test_mime_writes_a_single_body_part() {
	mut outbox := &MimeOutbox{}
	mailers, _ := new(
		config:     &config.Config{}
		transports: {
			'log': Transport(outbox)
		}
	)
	email := mailers.mailer().to(Address{
		email: 'taylor@laravel.com'
	}).render(context.background(), Message{
		text: 'x'.repeat(100) + ' café'
	})!
	raw := email.mime(context.background())!.bytestr()
	header, body := read_message(raw)
	assert first(header, 'Content-Type') == 'text/plain; charset=utf-8'
	assert first(header, 'Content-Transfer-Encoding') == 'quoted-printable'
	assert body == 'x'.repeat(75) + '=\r\n' + 'x'.repeat(25) + ' caf=C3=A9'
}
