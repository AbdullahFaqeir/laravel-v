module mail

import context
import encoding.base64
import time
import laravel.mime

// mime encodes the email as an RFC 5322 message, for transports that send
// raw messages, such as Amazon SES. Its headers leave out Bcc, so the
// transport gives the blind copies' addresses in its envelope.
//
// Inline images go in a multipart/related part beside the HTML body, or
// are attached when there's no HTML. It reads or downloads every
// attachment, and fails when they hold more than attachment_limit
// together. The Message-ID is the email's id at the sender's domain.
pub fn (e &Email) mime(ctx context.Context) ![]u8 {
	mut contents := [][]u8{}
	mut remaining := i64(attachment_limit)
	for attachment in e.attachments {
		read := attachment.read_within(ctx, remaining)!
		contents << read
		remaining -= i64(read.len)
	}

	mut out := []u8{}
	domain := e.from.email.all_after('@')
	write_header(mut out, 'Message-ID', '<' + e.id + '@' + (if e.from.email.contains('@') {
		domain
	} else {
		''
	}) + '>')
	write_header(mut out, 'Date', rfc1123z(time.now()))
	write_header(mut out, 'From', e.from.str())
	if e.to.len > 0 {
		write_header(mut out, 'To', address_list(e.to))
	}
	if e.cc.len > 0 {
		write_header(mut out, 'Cc', address_list(e.cc))
	}
	if e.reply_to.len > 0 {
		write_header(mut out, 'Reply-To', address_list(e.reply_to))
	}
	write_header(mut out, 'Subject', q_encode(e.subject))
	mut header_names := e.headers.keys()
	header_names.sort()
	for name in header_names {
		write_header(mut out, name, q_encode(e.headers[name]))
	}
	write_header(mut out, 'MIME-Version', '1.0')

	mut inline := []int{}
	mut attached := []int{}
	for i, attachment in e.attachments {
		if attachment.content_id != '' && e.html != '' {
			inline << i
		} else {
			attached << i
		}
	}
	mut body := e.alternative()
	if inline.len > 0 {
		mut parts := [body]
		for i in inline {
			parts << file_part(e.attachments[i], contents[i], 'inline')
		}
		body = multipart_of('related', parts)
	}
	if attached.len > 0 {
		mut parts := [body]
		for i in attached {
			parts << file_part(e.attachments[i], contents[i], 'attachment')
		}
		body = multipart_of('mixed', parts)
	}
	mut keys := body.header.keys()
	keys.sort()
	for name in keys {
		values := body.header[name]
		write_header(mut out, name, if values.len > 0 { values[0] } else { '' })
	}
	out << '\r\n'.bytes()
	out << body.body
	return out
}

fn write_header(mut out []u8, name string, value string) {
	out << '${name}: ${value}\r\n'.bytes()
}

// rfc1123z formats t in its zone as Go's time.RFC1123Z layout does:
// Mon, 02 Jan 2006 15:04:05 -0700.
fn rfc1123z(t time.Time) string {
	days := ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']
	months := ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']
	offset := time.offset()
	sign := if offset < 0 { '-' } else { '+' }
	abs := if offset < 0 { -offset } else { offset }
	day := days[int(t.day_of_week()) - 1]
	return '${day}, ${t.day:02d} ${months[t.month - 1]} ${t.year:04d} ${t.hour:02d}:${t.minute:02d}:${t.second:02d} ${sign}${abs / 3600:02d}${(abs % 3600) / 60:02d}'
}

// MimePart is a MIME part: its headers and its encoded body.
struct MimePart {
	header map[string][]string
	body   []u8
}

fn (e &Email) alternative() MimePart {
	text := text_part('text/plain', e.text)
	html := text_part('text/html', e.html)
	if e.html == '' {
		return text
	}
	if e.text == '' {
		return html
	}
	return multipart_of('alternative', [text, html])
}

fn text_part(content_type string, text string) MimePart {
	return MimePart{
		header: {
			'Content-Type':              [content_type + '; charset=utf-8']
			'Content-Transfer-Encoding': ['quoted-printable']
		}
		body:   mime.quoted_printable(text.bytes())
	}
}

fn file_part(attachment Attachment, data []u8, disposition string) MimePart {
	// check has parsed the content type, which may carry parameters of
	// its own, such as text/csv; charset=utf-8.
	media_type, parsed := mime.parse_media_type(attachment.content_type()) or {
		'', map[string]string{}
	}
	mut params := parsed.clone()
	params['name'] = attachment.name()
	mut header := {
		'Content-Type':              [mime.format_media_type(media_type, params)]
		'Content-Disposition':       [
			mime.format_media_type(disposition, {
				'filename': attachment.name()
			}),
		]
		'Content-Transfer-Encoding': ['base64']
	}
	if attachment.content_id != '' {
		header['Content-Id'] = ['<' + attachment.content_id + '>']
	}
	mut encoded := base64.encode(data)
	mut body := []u8{cap: encoded.len + encoded.len / 76 * 2 + 2}
	for encoded.len > 76 {
		body << encoded[..76].bytes()
		body << '\r\n'.bytes()
		encoded = encoded[76..]
	}
	body << encoded.bytes()
	body << '\r\n'.bytes()
	return MimePart{
		header: header
		body:   body
	}
}

fn multipart_of(subtype string, parts []MimePart) MimePart {
	mut w := mime.new_multipart_writer()
	for p in parts {
		w.create_part(p.header)
		w.write(p.body)
	}
	return MimePart{
		header: {
			'Content-Type': ['multipart/' + subtype + '; boundary=' + w.boundary]
		}
		body:   w.close()
	}
}
