// The parts of mail that need no application: addresses as Go's net/mail
// formats and reads them, encoded words as Go's mime package writes them,
// and the text that an email's HTML gives, as the Go and Rust ports'
// tests check it.
module mail

fn test_addresses_format_as_go_formats_them() {
	cases := {
		'"Taylor <Otwell>" <taylor@laravel.com>':                                                                                                                        Address{'Taylor <Otwell>', 'taylor@laravel.com'}
		'=?utf-8?q?J=C3=BCrgen_M=C3=BCller?= <j@x.de>':                                                                                                                 Address{'Jürgen Müller', 'j@x.de'}
		'=?utf-8?b?TcO8bGxlciwgSsO8cmdlbg==?= <j@x.de>':                                                                                                                Address{'Müller, Jürgen', 'j@x.de'}
		'"Tab\there \\"q\\" back\\\\slash" <a.b@c>':                                                                                                                    Address{'Tab\there "q" back\\slash', 'a.b@c'}
		'"X" <"a..b"@c>':                                                                                                                                                Address{'X', 'a..b@c'}
		'"X" <"weird local"@c>':                                                                                                                                         Address{'X', 'weird local@c'}
		'=?utf-8?q?=C3=9Cn=C3=AFc=C3=B8d=C3=A9_name_that_is_long_enough_to_need_sp?= =?utf-8?q?litting_across_several_encoded_words_here?= <a@b>':                   Address{'Ünïcødé name that is long enough to need splitting across several encoded words here', 'a@b'}
		'=?utf-8?b?w5xuw69jw7hkw6ksIG5hbWUgdGhhdCBpcyBsb25nIGVub3VnaCB0byBuZWVk?= =?utf-8?b?IHNwbGl0dGluZyBhY3Jvc3Mgc2V2ZXJhbCBlbmNvZGVkIHdvcmRzIGhlcmU=?= <a@b>': Address{'Ünïcødé, name that is long enough to need splitting across several encoded words here', 'a@b'}
		'taylor@laravel.com':                                                                                                                                            Address{'', 'taylor@laravel.com'}
	}
	for want, address in cases {
		assert address.str() == want
	}
	assert q_encode('Your order_shipped? = ✓ and a really long subject line that keeps going on') == '=?utf-8?q?Your_order=5Fshipped=3F_=3D_=E2=9C=93_and_a_really_long_subject?= =?utf-8?q?_line_that_keeps_going_on?='
	assert q_encode('Plain subject') == 'Plain subject'
}

fn test_email_addresses_are_read_as_go_reads_them() {
	cases := {
		'taylor@laravel.com': true
		'taylor':             false
		'a..b@c':             false
		'.a@b':               false
		'a@b.':               false
		'a@[127.0.0.1]':      true
		'a@[::1]':            true
		'a@[1.2.3]':          false
		'"q"@b':              false
		'jürgen@bücher.de':   true
		'a@b c':              false
		' a@b':               false
		'a@b(c)':             false
		'a@localhost':        true
		'a+b@c-d.e':          true
		'a@[IPv6:::1]':       false
		'a@[01.2.3.4]':       false
	}
	for email, valid in cases {
		assert is_email(email) == valid, email
	}
}

fn test_the_text_version_follows_the_html_structure() {
	cases := {
		'paragraphs, links, and headings':                                         [
			'<h1>Your order\n shipped</h1><p>Hi <b>Taylor</b>,\n   order #42 is on its way.</p>' +
				'<p><a href="https://acme.test/track">Track your order</a></p>' +
				'<p>Questions? <a href="mailto:help@acme.test">help@acme.test</a> or <a href="https://acme.test">https://acme.test</a></p>',
			'Your order shipped\n==================\n\nHi Taylor, order #42 is on its way.\n\nTrack your order: https://acme.test/track\n\nQuestions? help@acme.test or https://acme.test',
		]
		'entities decode once':                                                    [
			'<p>Q&amp;A with &lt;b&gt;Ann&lt;/b&gt; &copy; Acme&nbsp;Inc &amp;amp; &#x1F600; &bogus;</p>',
			'Q&A with <b>Ann</b> © Acme Inc &amp; 😀 &bogus;',
		]
		'layout tables are blocks and data tables are rows':                       [
			'<table role="presentation"><tr><td>Acme</td></tr><tr><td>Body</td></tr></table>' +
				'<table><thead><tr><th>Item</th><th>Price</th></tr></thead><tbody><tr><td>Mug<td>$12</tr><tr><td>Tee</td><td>$20</td></tr></tbody></table>',
			'Acme\n\nBody\n\nItem | Price\nMug | $12\nTee | $20',
		]
		'quotes, lists, breaks, and preformatted text':                            [
			'<blockquote><p>Arriving Friday</p><p>Signed for</p></blockquote>' +
				'<ul><li>One<li>Two</ul><ol><li>First</li><li><p>Second</p><p>more</p></li></ol>' +
				'<p>Line one<br>Line two</p><pre>  keep\n    this</pre><hr>',
			'    Arriving Friday\n\n    Signed for\n\n- One\n- Two\n\n1. First\n2. Second\n   more\n\nLine one\nLine two\n\n  keep\n    this\n\n---',
		]
		'heads, styles, scripts, comments, and images without alt text disappear': [
			'<!DOCTYPE html><html><head><title>Acme</title><style>p { color: red; }</style></head>' +
				'<body><!-- hidden --><script>alert(1)</script><img src="a.png"><img src="b.png" alt="Logo"><p>Shown</p></body></html>',
			'Logo\n\nShown',
		]
		'broken markup still gives its text':                                      [
			'<p>Open <b>bold</p><p>Next</i> 3 < 4 <',
			'Open bold\n\nNext 3 < 4 <',
		]
		'an unclosed tag still gives its link':                                    [
			"<a href='https://acme.test'",
			'https://acme.test',
		]
		'outlook conditional comments disappear':                                  [
			'<!--[if mso]><table width="560"><tr><td><![endif]--><p>Only in Outlook\'s table</p><!--[if mso]></td></tr></table><![endif]-->',
			"Only in Outlook's table",
		]
	}
	for name, c in cases {
		got := text_from_html(c[0])
		assert got == c[1], '${name}: ${got}'
	}
}

fn test_attachments_name_and_type_themselves() {
	assert attach_url('https://acme.test/files/report.pdf?sig=1#page=2').name() == 'report.pdf'
	assert attach_url('https://acme.test/files/report.pdf').content_type() == 'application/pdf'
	assert attach_file('storage/invoices/9.csv').name() == '9.csv'
	assert attach_data([]u8{}, '').name() == 'attachment'
	assert attach_data([]u8{}, 'blob').content_type() == 'application/octet-stream'
	assert attach_data([]u8{}, 'a.pdf').with_mime('application/x-pdf').as('b.pdf').content_type() == 'application/x-pdf'
}

fn test_a_rejected_email_is_permanent_for_a_client_error() {
	for status, permanent in {
		422: true
		400: true
		408: false
		409: false
		429: false
		500: false
		503: false
	} {
		assert RejectedError{
			status: status
		}.permanent() == permanent, '${status}'
	}
}

fn test_url_attachments_must_use_https_without_credentials() {
	for link in ['http://acme.test/a.pdf', 'https://user:secret@acme.test/a.pdf',
		'https://@acme.test/a.pdf', 'https:///a.pdf'] {
		attach_url(link).check() or {
			assert err.msg().contains("must use HTTPS and can't include credentials"), err.msg()
			continue
		}
		assert false, link
	}
	attach_url('https://acme.test/files/a.pdf?sig=a@b').check()!
}
