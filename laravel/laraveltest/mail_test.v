// Email in an application, as the Go port's mail_test.go, mailtest_test.go
// and resend_test.go check it, with the Rust port's Jinja views.
module laraveltest

import context
import net.http
import os
import sync
import time
import laravel
import laravel.config
import laravel.jinja
import laravel.log
import laravel.mail
import laravel.mail.resend
import laravel.mailtest
import laravel.routing
import laravel.tracing
import laravel.web

const mail_views = {
	'mails/order-shipped.html':      '{% extends "laravel::mail.message" %}
{% import "laravel::mail.components" as mail %}
{% block content %}
<h1>Your order shipped</h1>
<p>Order #{{ id }} is on its way.</p>
{% call mail.panel() %}Arriving {{ eta }}{% endcall %}
{{ mail.button("Track your order", url("/orders/" ~ id ~ "/track")) }}
{% endblock %}'
	'mails/order-shipped-text.html': 'Order #{{ id }} shipped & arrives {{ eta }}.
Track it at {{ url("/orders/" ~ id ~ "/track") }}'
	'mails/receipt.html':            '{% extends "laravel::mail.message" %}
{% import "laravel::mail.components" as mail %}
{% block content %}
<p>Thanks for your order.</p>
{% if not mail_text %}<img src="https://acme.test/hero.png" alt="">{% endif %}
{{ mail.button("View receipt", receipt, color="secondary", align="center") }}
<!--[if mso]><table width="560"><tr><td><![endif]--><p>Only in Outlook&#39;s table</p><!--[if mso]></td></tr></table><![endif]-->
{% endblock %}
{% block subcopy %}{% call mail.subcopy() %}Or open <a href="{{ receipt }}">{{ receipt }}</a>{% endcall %}{% endblock %}
{% block footer %}{% call mail.footer() %}Acme Inc.{% endcall %}{% endblock %}'
	'mails/routed.html':             '<a href="{{ route("orders.show", 7) }}">Your order</a>'
	'mails/csrf.html':               '{{ csrf_field() }}'
	'mails/hostile.html':            '<a href="{{ link }}">{{ link }}</a>'
}

struct ShippedOrder {
	id  int
	eta string
}

struct OrderShipped {
	order int
}

fn (m OrderShipped) build() mail.Message {
	return mail.Message{
		subject: 'Your order has shipped'
		view:    'mails.order-shipped'
		data:    mail.data(ShippedOrder{
			id:  m.order
			eta: 'Friday'
		})
	}
}

struct MailCustomer {
	name  string
	email string
}

fn (u MailCustomer) mail_address() mail.Address {
	return mail.Address{
		name:  u.name
		email: u.email
	}
}

// MailOutbox is a transport that keeps what it's given.
@[heap]
struct MailOutbox {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	emails []&mail.Email
}

fn (mut o MailOutbox) send(_ context.Context, email &mail.Email) ! {
	o.mu.lock()
	o.emails << email
	o.mu.unlock()
}

fn (mut o MailOutbox) sent() []&mail.Email {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	return o.emails.clone()
}

// FailingMailer is a transport whose provider is down.
struct FailingMailer {}

fn (mut f FailingMailer) send(_ context.Context, _ &mail.Email) ! {
	return error('Resend is down')
}

fn mail_routes(mut route routing.Router, _ &config.Config) {
	route.post('/orders/{order}/ship', fn (mut r web.Request) web.Response {
		customer := MailCustomer{'Taylor Otwell', 'taylor@laravel.com'}
		mail.to(customer).send(r, OrderShipped{
			order: 42
		}) or { return web.fail(err) }
		return web.redirect('/orders/42')
	}).name('orders.ship')
	route.get('/orders/{order}', fn (mut r web.Request) web.Response {
		return web.html('')
	}).name('orders.show')
}

fn mail_options(name string) laravel.Options {
	return laravel.Options{
		root:   os.join_path(os.temp_dir(), 'mail_${name}_${os.getpid()}')
		env:    {
			'APP_NAME': 'Acme'
			'APP_URL':  'https://acme.test'
		}
		views:  mail_views
		routes: laravel.Routes{
			api: mail_routes
		}
	}
}

fn mail_client(name string) &Client {
	return new(mail_options(name), Setup{})
}

fn mail_context(name string) context.Context {
	return mail_client(name).context()
}

fn test_a_mailable_renders_its_view_and_a_text_version() {
	client := mail_client('renders')
	fake := mailtest.new(client.context())

	client.post('/api/orders/42/ship', {}).assert_redirect('/orders/42')

	sent := fake.sent[OrderShipped]()
	assert sent.len == 1
	email := sent[0].email
	assert email.subject == 'Your order has shipped' && email.has_to('TAYLOR@laravel.com')
	assert email.from == mail.Address{'Acme', 'hello@example.com'}, 'from ${email.from}, want MAIL_FROM_ADDRESS and MAIL_FROM_NAME'
	for want in ['<h1>Your order shipped</h1>', 'href="https://acme.test/orders/42/track"',
		'class="panel"', '<title>Acme</title>'] {
		assert email.html.contains(want), 'the HTML body lacks ${want}:\n${email.html}'
	}
	assert email.text == 'Acme: https://acme.test

Your order shipped
==================

Order #42 is on its way.

    Arriving Friday

Track your order: https://acme.test/orders/42/track

© Acme. All rights reserved.'
	assert sent[0].mailable.order == 42
	fake.assert_sent[OrderShipped]()
	fake.assert_sent_times[OrderShipped](1)
	fake.assert_sent_matching(fn (m OrderShipped, email &mail.Email) bool {
		return m.order == 42 && email.has_to('taylor@laravel.com')
	})
	fake.assert_not_sent[mail.Message]()
}

fn test_an_email_fills_the_layouts_blocks() {
	email := mail.render(mail_context('blocks'), mail.Message{
		view: 'mails.receipt'
		data: mail.data({
			'receipt': 'https://acme.test/receipts/9'
		})
	})!
	assert email.text == "Acme: https://acme.test\n\nThanks for your order.\n\nView receipt: https://acme.test/receipts/9\n\nOnly in Outlook's table\n\nOr open https://acme.test/receipts/9\n\nAcme Inc."
	for want in ['hero.png', 'align="center"', 'margin: 8px auto 24px;', 'button-secondary',
		'Acme Inc.'] {
		assert email.html.contains(want), 'the HTML body lacks ${want}'
	}
	assert !email.html.contains('All rights reserved'), 'the default footer still shows'
}

fn test_outlook_sees_its_conditional_comments() {
	email := mail.render(mail_context('outlook'), mail.Message{
		view: 'mails.receipt'
		data: mail.data({
			'receipt': 'https://acme.test/receipts/9'
		})
	})!
	for want in ['<!--[if mso]><noscript><xml><o:OfficeDocumentSettings>',
		'<!--[if mso]><table width="560"><tr><td><![endif]--><p>Only in Outlook&#39;s table</p><!--[if mso]></td></tr></table><![endif]-->'] {
		assert email.html.contains(want), 'the HTML body lacks ${want}:\n${email.html}'
	}
	assert !email.text.contains('mso') && !email.text.contains('<table'), 'the text body shows Outlook\'s markup: ${email.text}'
}

fn test_mail_views_read_the_application_without_a_request() {
	ctx := mail_context('no_request')

	email := mail.render(ctx, mail.Message{
		view: 'mails.routed'
	})!
	assert email.html.contains('href="https://acme.test/api/orders/7"'), 'route in a mail view gave ${email.html}'

	mail.render(ctx, mail.Message{
		view: 'mails.csrf'
	}) or {
		assert err.msg().contains("`csrf_field()` needs the request, which an email's views never see: leave it out of mail views"), err.msg()
		return
	}
	assert false, 'csrf_field in a mail view rendered'
}

fn test_mail_views_rendered_during_a_request_never_read_it() {
	client := new(laravel.Options{
		...mail_options('during_request')
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/preview', fn (mut r web.Request) web.Response {
					mail.render(r, mail.Message{
						view: 'mails.csrf'
					}) or { return web.text(err.msg()) }
					return web.text('rendered')
				})
			}
		}
	}, Setup{})
	client.get('/preview').assert_ok().assert_see('leave it out of mail views')
}

fn test_international_domains_send_in_their_ascii_form() {
	email := mail.to(mail.Address{
		email: 'jürgen@bücher.de'
	}).render(mail_context('idna'), mail.Message{
		text: 'Hallo'
	})!
	assert email.to[0].email == 'jürgen@xn--bcher-kva.de'
	assert email.has_to('JÜRGEN@bücher.de') && email.has_to('jürgen@xn--bcher-kva.de'), 'to ${email.to}'
}

fn test_an_invalid_email_fails_before_reaching_the_transport() {
	client := mail_client('invalid')
	fake := mailtest.new(client.context())
	ctx := client.context()
	to := mail.Address{
		email: 'taylor@laravel.com'
	}
	big := []u8{len: mail.attachment_limit}
	cases := [
		InvalidMail{mail.to(), mail.Message{
			text: 'Hi'
		}, 'has no recipients'},
		InvalidMail{mail.to(mail.Address{ email: 'taylor' }), mail.Message{
			text: 'Hi'
		}, 'recipient address "taylor"'},
		InvalidMail{mail.to(to), mail.Message{
			subject: 'Hi\r\nBcc: victim@example.com'
		}, 'the subject'},
		InvalidMail{mail.to(to), mail.Message{
			headers: {
				'Bcc': 'victim@example.com'
			}
		}, 'the Bcc header comes from'},
		InvalidMail{mail.to(to), mail.Message{
			headers: {
				'X-Campaign': 'a\nb'
			}
		}, 'X-Campaign header'},
		InvalidMail{mail.to(to), mail.Message{
			tags: {
				'category': 'order shipped'
			}
		}, "category tag's value"},
		InvalidMail{mail.to(to), mail.Message{
			attachments: [mail.attach_url('http://acme.test/a.pdf')]
		}, 'must use HTTPS'},
		InvalidMail{mail.to(to), mail.Message{
			attachments: [mail.attach_data([]u8{}, 'a.pdf').with_mime('application/pdf\r\nBcc: x')]
		}, "isn't valid"},
		InvalidMail{mail.to(to), mail.Message{
			attachments: [mail.attach_data(big, 'a.bin'),
				mail.attach_data('x'.bytes(), 'b.bin')]
		}, "b.bin takes the email's attachments over 25 MiB"},
	]
	for c in cases {
		c.mailer.send(ctx, c.message) or {
			assert err.msg().contains(c.want), 'got ${err.msg()}, want an error containing ${c.want}'
			continue
		}
		assert false, 'sent, want an error containing ${c.want}'
	}
	fake.assert_nothing_sent()
}

struct InvalidMail {
	mailer  mail.Mailer
	message mail.Message
	want    string
}

fn mailer_options(name string, mailer string, transports map[string]mail.Transport) laravel.Options {
	mut opts := mail_options(name)
	return laravel.Options{
		...opts
		env:     {
			'APP_NAME':    'Acme'
			'APP_URL':     'https://acme.test'
			'MAIL_MAILER': mailer
		}
		mailers: transports
	}
}

fn test_use_sends_through_another_mailer() {
	mut postmark, mut ses := &MailOutbox{}, &MailOutbox{}
	ctx := new(mailer_options('use', 'postmark', {
		'postmark': mail.Transport(postmark)
		'ses':      mail.Transport(ses)
	}), Setup{}).context()

	mail.use('ses').to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text: 'Hi'
	})!
	assert ses.sent().len == 1 && postmark.sent().len == 0, 'ses sent ${ses.sent().len} and postmark ${postmark.sent().len}, want ses alone to send one'
	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text: 'Hi'
	})!
	assert postmark.sent().len == 1, 'the default mailer sent ${postmark.sent().len}'
}

fn test_a_package_adds_a_mailer() {
	mut from_package, mut own := &MailOutbox{}, &MailOutbox{}
	to := mail.addr('taylor@laravel.com')
	package_provider := laravel.ServiceProvider{
		name:     'postmark'
		register: fn [mut from_package] (mut app laravel.Registrar) {
			app.mailer('postmark', mail.Transport(from_package))
		}
	}
	ctx := new(laravel.Options{
		...mailer_options('package', 'postmark', {})
		providers: [package_provider]
	}, Setup{}).context()
	mail.to(to).send(ctx, mail.Message{
		text: 'Hi'
	})!
	assert from_package.sent().len == 1, "the package's mailer sent ${from_package.sent().len}, want 1"

	replaced := new(laravel.Options{
		...mailer_options('package_replaced', 'postmark', {
			'postmark': mail.Transport(own)
		})
		providers: [package_provider]
	}, Setup{}).context()
	mail.to(to).send(replaced, mail.Message{
		text: 'Hi'
	})!
	assert own.sent().len == 1 && from_package.sent().len == 1, "the application's mailer sent ${own.sent().len} and the package's ${from_package.sent().len}, want one more from the application's"
}

fn test_the_failover_mailer_tries_each_mailer_in_turn() {
	mut backup := &MailOutbox{}
	mut logs := &MailLogs{}
	// Without config.mail.failover, the failover mailer tries resend, then
	// ses.
	ctx := new(laravel.Options{
		...mailer_options('failover', 'failover', {
			'resend': mail.Transport(FailingMailer{})
			'ses':    mail.Transport(backup)
		})
		logger: log.new(log.new_text_handler(logs, level: log.level_debug))
	}, Setup{}).context()

	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text: 'Hi'
	})!
	assert backup.sent().len == 1, 'the backup sent ${backup.sent().len}, want 1'
	assert logs.all().contains('the resend mailer failed') && logs.all().contains('Resend is down'), 'logs lack the failover warning:\n${logs.all()}'
}

fn test_the_failover_mailer_tries_the_mailers_that_the_configuration_lists() {
	mut resend_box := &MailOutbox{}
	ctx := new(laravel.Options{
		...mailer_options('failover_listed', 'failover', {
			'resend': mail.Transport(resend_box)
			'ses':    mail.Transport(FailingMailer{})
		})
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.mail.failover = ['ses', 'resend']
		}
	}, Setup{}).context()

	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text: 'Hi'
	})!
	assert resend_box.sent().len == 1, 'resend sent ${resend_box.sent().len} after ses failed, want 1'
}

fn test_a_failover_whose_every_mailer_fails_names_each_failure() {
	ctx := new(laravel.Options{
		...mailer_options('failover_down', 'failover', {
			'resend': mail.Transport(FailingMailer{})
			'ses':    mail.Transport(FailingMailer{})
		})
		logger: log.discard()
	}, Setup{}).context()
	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text: 'Hi'
	}) or {
		assert err.msg() == "mail: the failover mailer didn't send the email: the resend mailer: Resend is down\nthe ses mailer: Resend is down"
		return
	}
	assert false, 'sent through mailers that all fail'
}

fn test_a_mailable_that_names_its_recipients_sends_without_to() {
	client := mail_client('own_recipients')
	fake := mailtest.new(client.context())
	ctx := client.context()
	message := mail.Message{
		to:      [mail.addr('taylor@laravel.com')]
		subject: 'Invoice paid'
		text:    'Thanks.'
	}

	mail.send(ctx, message)!
	mail.send(ctx, mail.Message{
		text: 'Nobody'
	}) or { assert err.msg().contains('no recipients'), err.msg() }

	fake.assert_sent_matching(fn (_ mail.Message, email &mail.Email) bool {
		return email.has_to('taylor@laravel.com')
	})
}

// MailLogs collects what a logger writes.
@[heap]
struct MailLogs {
mut:
	mu   sync.Mutex
	text string
}

fn (mut l MailLogs) write(buf []u8) !int {
	l.mu.lock()
	l.text += buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn (mut l MailLogs) all() string {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.text
}

// mail_startup_problem returns why an application doesn't start, or ''.
fn mail_startup_problem(opts laravel.Options) string {
	try_new(opts, Setup{}) or { return err.msg() }
	return ''
}

// MailSpans records the spans a tracer starts.
@[heap]
struct MailSpans {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	spans []&MailSpan
}

@[heap]
struct MailSpan {
	name string
	kind tracing.Kind
mut:
	attrs  map[string]string
	failed string
	ended  bool
}

fn (mut s MailSpan) set(attr tracing.Attr) {
	s.attrs[attr.key] = attr.value
}

fn (mut s MailSpan) end(failed ?IError) {
	s.ended = true
	if e := failed {
		s.failed = e.msg()
	}
}

fn (mut t MailSpans) start(ctx context.Context, name string, kind tracing.Kind, _ time.Time, attrs []tracing.Attr) (context.Context, tracing.Span) {
	mut span := &MailSpan{
		name: name
		kind: kind
	}
	for attr in attrs {
		span.attrs[attr.key] = attr.value
	}
	t.mu.lock()
	t.spans << span
	t.mu.unlock()
	return ctx, span
}

fn (mut t MailSpans) named(name string) ?&MailSpan {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	for span in t.spans {
		if span.name == name {
			return span
		}
	}
	return none
}

fn test_an_email_is_traced_from_its_render_to_its_send() {
	mut postmark := &MailOutbox{}
	mut spans := &MailSpans{}
	base := new(mailer_options('traced', 'postmark', {
		'postmark': mail.Transport(postmark)
	}), Setup{}).context()
	ctx := tracing.with_tracer(base, tracing.Tracer(spans))

	mail.to(MailCustomer{'Taylor Otwell', 'taylor@laravel.com'}).send(ctx, OrderShipped{
		order: 42
	})!

	id := postmark.sent()[0].id
	render := spans.named('mail.render') or { panic('no mail.render span') }
	send := spans.named('mail.send') or { panic('no mail.send span') }
	assert render.attrs == {
		'mail.mailable':   'OrderShipped'
		'mail.message.id': id
	}
	assert send.kind == .client
	assert send.attrs == {
		'mail.mailer':     'postmark'
		'mail.transport':  'MailOutbox'
		'mail.message.id': id
		'mail.recipients': '1'
	}
	assert render.ended && send.ended && send.failed == ''
	for span in spans.spans {
		for key, value in span.attrs {
			assert !value.contains('taylor@laravel.com') && !value.contains('shipped'), 'the span ${span.name} holds ${key}=${value}, an address or subject'
		}
	}
}

fn test_a_failed_send_marks_its_span_as_failed() {
	mut spans := &MailSpans{}
	client := new(mailer_options('traced_failure', 'resend', {
		'resend': mail.Transport(FailingMailer{})
	}), Setup{})
	client.post('/api/orders/42/ship', {}).assert_status(500)

	ctx := tracing.with_tracer(client.context(), tracing.Tracer(spans))
	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text: 'Hi'
	}) or { assert err.msg() == "mail: the resend mailer didn't send the email: Resend is down" }
	send := spans.named('mail.send') or { panic('the failed send started no mail.send span') }
	assert send.failed == 'Resend is down', "the failed send's span failed with ${send.failed}, want the transport's message"
}

fn test_an_unknown_mailer_fails_the_application() {
	problems := mail_startup_problem(laravel.Options{
		root:      os.temp_dir()
		env:       {
			'MAIL_MAILER': 'postmark'
		}
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.mail.failover = ['resend', 'sparkpost']
		}
	})
	for want in ['MAIL_MAILER is set to "postmark", which isn\'t a mailer: use one of failover, log, resend',
		'the failover mailer names "sparkpost", which isn\'t a mailer: use one of log, resend'] {
		assert problems.contains(want), problems
	}
}

fn test_text_replaces_the_generated_version() {
	email := mail.render(mail_context('own_text'), mail.Message{
		html: '<p>Hi</p>'
		text: 'Written by hand'
	})!
	assert email.html == '<p>Hi</p>' && email.text == 'Written by hand'
}

fn test_an_email_may_have_a_text_view_of_its_own() {
	email := mail.render(mail_context('text_view'), mail.Message{
		view:      'mails.order-shipped'
		text_view: 'mails.order-shipped-text'
		data:      mail.data(ShippedOrder{
			id:  42
			eta: '<Friday>'
		})
	})!
	// A text view escapes nothing, so the text shows & and < as they are.
	assert email.text == 'Order #42 shipped & arrives <Friday>.\nTrack it at https://acme.test/orders/42/track'
	assert email.html.contains('Arriving &lt;Friday&gt;'), "the HTML body doesn't escape the ETA:\n${email.html}"
}

fn test_an_application_replaces_the_mail_components() {
	mut views := mail_views.clone()
	views['vendor/laravel/mail/components.html'] = '{% macro button(label, url) %}{% if mail_text %}<p>{{ label }} at {{ url }}</p>{% else %}<a href="{{ url }}" class="override">{{ label }} →</a>{% endif %}{% endmacro %}{% macro panel() %}<div class="mine">{{ caller() }}</div>{% endmacro %}{% macro header(name, url, logo=none) %}{% endmacro %}{% macro footer() %}{{ caller() }}{% endmacro %}'
	ctx := new(laravel.Options{
		...mail_options('components')
		views: views
	}, Setup{}).context()

	email := mail.render(ctx, OrderShipped{
		order: 42
	})!
	assert email.html.contains('<a href="https://acme.test/orders/42/track" class="override">Track your order →</a>'), "the button isn't the application's:\n${email.html}"
	assert !email.html.contains('class="button-cell"'), "Laravel's button still shows"
	// The layout is still Laravel's.
	assert email.html.contains('<title>Acme</title>') && email.html.contains('&copy; Acme. All rights reserved.')
	assert email.text.contains('Track your order at https://acme.test/orders/42/track'), email.text
}

fn test_mail_views_escape_what_they_show() {
	email := mail.render(mail_context('hostile'), mail.Message{
		view: 'mails.hostile'
		data: mail.data({
			'link': 'javascript:alert("<x>")'
		})
	})!
	assert !email.html.contains('<x>'), 'the hostile value wasn\'t escaped: ${email.html}'
	assert email.html.contains('&lt;x&gt;')
	// The text body leaves javascript: links out.
	assert email.text == 'javascript:alert("<x>")'
}

fn test_the_mail_logo_shows_in_the_header() {
	ctx := new(laravel.Options{
		...mail_options('logo')
		env: {
			'APP_NAME':      'Acme'
			'APP_URL':       'https://acme.test'
			'MAIL_LOGO_URL': 'https://acme.test/logo.png'
		}
	}, Setup{}).context()
	email := mail.render(ctx, OrderShipped{
		order: 42
	})!
	assert email.html.starts_with('<!DOCTYPE html>')
	assert email.html.contains('<img src="https://acme.test/logo.png" alt="Acme"'), email.html
	assert email.text.starts_with('Acme: https://acme.test\n\n'), email.text
}

fn test_addr_builds_recipient_addresses() {
	client := mail_client('addr')
	fake := mailtest.new(client.context())

	mail.to(mail.addr('ops@example.com')).cc(mail.addr('taylor@laravel.com', 'Taylor Otwell')).send(client.context(),
		mail.Message{
		subject: 'Deployed'
		text:    'Release live.'
	})!

	sent := fake.sent[mail.Message]()
	assert sent.len == 1
	email := sent[0].email
	assert email.to.len == 1 && email.to[0].email == 'ops@example.com' && email.to[0].name == ''
	assert email.cc.len == 1 && email.cc[0].email == 'taylor@laravel.com' && email.cc[0].name == 'Taylor Otwell'
}

fn test_a_mailer_is_kept_and_reused_without_sharing_its_recipients() {
	client := mail_client('reuse')
	fake := mailtest.new(client.context())
	ctx := client.context()
	team := mail.to(mail.addr('team@acme.test'))
	team.cc(mail.addr('a@acme.test')).send(ctx, mail.Message{
		text: 'One'
	})!
	team.cc(mail.addr('b@acme.test')).send(ctx, mail.Message{
		text: 'Two'
	})!
	emails := fake.emails()
	assert emails.len == 2
	assert emails[0].cc.map(it.email) == ['a@acme.test']
	assert emails[1].cc.map(it.email) == ['b@acme.test']
}

fn test_log_transport_logs_the_text_body_at_info() {
	email := &mail.Email{
		id:      'msg-1'
		from:    mail.addr('app@example.com')
		to:      [mail.addr('taylor@laravel.com')]
		subject: 'Reset password'
		html:    '<p>Click https://example.test/reset</p>'
		text:    'Visit https://example.test/reset to reset your password.'
	}

	mut info := &MailLogs{}
	mut at_info := mail.LogTransport{
		logger: log.new(log.new_text_handler(info, level: log.level_info))
	}
	at_info.send(context.background(), email)!
	assert info.all().contains('Visit https://example.test/reset to reset your password.'), 'expected the text body in the info log, got:\n${info.all()}'
	assert !info.all().contains('<p>Click'), 'did not expect the HTML body in the info log, got:\n${info.all()}'

	mut debug := &MailLogs{}
	mut at_debug := mail.LogTransport{
		logger: log.new(log.new_text_handler(debug, level: log.level_debug))
	}
	at_debug.send(context.background(), email)!
	assert debug.all().contains('<p>Click https://example.test/reset</p>'), 'expected the HTML body in the debug log, got:\n${debug.all()}'
}

fn test_the_log_mailer_is_the_default() {
	mut logs := &MailLogs{}
	ctx := new(laravel.Options{
		...mail_options('log_default')
		logger: log.new(log.new_text_handler(logs, level: log.level_info))
	}, Setup{}).context()
	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		subject: 'Hi'
		text:    'Hello there'
	})!
	assert logs.all().contains('mail logged') && logs.all().contains('Hello there'), logs.all()
}

fn test_mailtest_assertions_fail_with_what_was_sent() {
	client := mail_client('assertions')
	fake := mailtest.new(client.context())
	ctx := client.context()
	mail.to(mail.addr('taylor@laravel.com')).send(ctx, OrderShipped{
		order: 7
	})!
	fake.assert_sent[OrderShipped]()
	fake.assert_not_sent[mail.Message]()
	assert fake.emails()[0].mailable_name == 'OrderShipped'
	assert fake.sent[mail.Message]().len == 0
	mut mailers := mail.mailers_of(ctx) or { panic('no mailers') }
	assert !mailers.fake(mail.Transport(&MailOutbox{})), 'a second fake replaced the first'
}

// Resend's API, served from a port of the test's own.

@[heap]
struct ResendApi {
	status int
	answer string
mut:
	mu       &sync.Mutex = sync.new_mutex()
	path     string
	header   http.Header
	received string
}

fn (mut s ResendApi) handle(req http.Request) http.Response {
	s.mu.lock()
	s.path = req.url
	s.header = req.header
	s.received = req.data
	s.mu.unlock()
	mut res := http.new_response(body: s.answer)
	res.set_status(http.status_from_int(s.status))
	res.header.set(.content_type, 'application/json')
	return res
}

fn serve_resend(mut api ResendApi, port int) string {
	mut server := &http.Server{
		addr:    '127.0.0.1:${port}'
		handler: api
	}
	spawn fn [mut server] () {
		server.listen_and_serve()
	}()
	server.wait_till_running() or { panic(err) }
	return 'http://127.0.0.1:${port}'
}

fn resend_port(n int) int {
	return 40000 + (os.getpid() % 20000) + n
}

// resend_context is the context of a test application, whose HTTP client
// the transport sends with.
fn resend_context() context.Context {
	return new(laravel.Options{
		root: '/nonexistent-laravel-root'
	}).context()
}

fn resend_render(message mail.Message) &mail.Email {
	mailers, _ := mail.new(
		config:     &config.Config{}
		transports: {
			'log': mail.Transport(mail.LogTransport{})
		}
	)
	return mailers.mailer().to(mail.Address{'Taylor', 'taylor@laravel.com'}).render(context.background(),
		message) or { panic(err) }
}

fn test_resend_receives_the_email() {
	mut api := &ResendApi{
		status: 200
		answer: '{"id":"re_1"}'
	}
	url := serve_resend(mut api, resend_port(0))
	email := resend_render(mail.Message{
		subject:     'Welcome'
		text:        'Hi'
		bcc:         [mail.addr('audit@acme.test')]
		tags:        {
			'category': 'welcome'
		}
		headers:     {
			'X-Campaign': 'fall'
		}
		attachments: [mail.attach_data('PDF'.bytes(), 'a.pdf'),
			mail.attach_url('https://acme.test/b.pdf')]
		options:     [mail.TransportOption(resend.Topic{
			id: 'product-updates'
		})]
	})
	mut transport := resend.Transport{
		key:      're_123'
		endpoint: url
	}
	transport.send(resend_context(), email)!

	assert api.path == '/emails'
	assert api.header.get(.authorization) or { '' } == 'Bearer re_123'
	assert api.header.get_custom('Idempotency-Key') or { '' } == email.id
	got := jinja.from_json(api.received)!
	want := jinja.from_json('{"from":"\\"Laravel\\" <hello@example.com>","to":["\\"Taylor\\" <taylor@laravel.com>"],"bcc":["audit@acme.test"],"subject":"Welcome","text":"Hi","headers":{"X-Campaign":"fall"},"tags":[{"name":"category","value":"welcome"}],"attachments":[{"filename":"a.pdf","content_type":"application/pdf","content":"UERG"},{"filename":"b.pdf","content_type":"application/pdf","path":"https://acme.test/b.pdf"}],"topic_id":"product-updates"}')!
	assert jinja.marshal(got, jinja.MarshalOptions{})! == jinja.marshal(want, jinja.MarshalOptions{})!
}

fn test_a_resend_template_supplies_the_body() {
	mut api := &ResendApi{
		status: 200
		answer: '{"id":"re_1"}'
	}
	url := serve_resend(mut api, resend_port(1))
	template := resend.Template{
		id:        'welcome'
		variables: mail.data({
			'CTA_LINK': 'https://acme.test/start'
		})
	}
	mut transport := resend.Transport{
		key:      're_123'
		endpoint: url
	}
	transport.send(resend_context(), resend_render(mail.Message{
		options: [mail.TransportOption(template)]
	}))!
	assert api.received.contains('"template":{"id":"welcome","variables":{"CTA_LINK":"https://acme.test/start"}}'), api.received

	transport.send(resend_context(), resend_render(mail.Message{
		text:    'Hi'
		options: [mail.TransportOption(template)]
	})) or {
		assert err.msg().contains("can't set view or text"), err.msg()
		return
	}
	assert false, 'a template with a body sent'
}

fn test_a_resend_rejection_shows_its_message() {
	mut api := &ResendApi{
		status: 422
		answer: '{"statusCode":422,"message":"Invalid to field."}'
	}
	url := serve_resend(mut api, resend_port(2))
	mut transport := resend.Transport{
		key:      're_123'
		endpoint: url
	}
	transport.send(resend_context(), resend_render(mail.Message{
		text: 'Hi'
	})) or {
		assert err.msg().contains('HTTP 422: Invalid to field.'), err.msg()
		assert err is mail.RejectedError
		if err is mail.RejectedError {
			assert err.status == 422 && err.permanent()
		}
	}
	mut keyless := resend.Transport{
		endpoint: url
	}
	keyless.send(resend_context(), resend_render(mail.Message{
		text: 'Hi'
	})) or {
		assert err.msg().contains('set RESEND_API_KEY'), err.msg()
		return
	}
	assert false, 'sent without a key'
}

fn test_the_resend_mailer_names_its_provider_in_the_span() {
	mut api := &ResendApi{
		status: 200
		answer: '{"id":"re_1"}'
	}
	url := serve_resend(mut api, resend_port(3))
	mut spans := &MailSpans{}
	base := new(mailer_options('resend_span', 'resend', {
		'resend': mail.Transport(&resend.Transport{
			key:      're_123'
			endpoint: url
		})
	}), Setup{}).context()
	ctx := tracing.with_tracer(base, tracing.Tracer(spans))
	mail.to(mail.addr('taylor@laravel.com')).send(ctx, mail.Message{
		text: 'Hi'
	})!
	send := spans.named('mail.send') or { panic('no mail.send span') }
	assert send.attrs['mail.transport'] == 'resend' && send.attrs['mail.mailer'] == 'resend'
	// The ID Resend gave the email is on its span.
	assert send.attrs['mail.provider.message_id'] == 're_1', '${send.attrs}'
	assert api.received.contains('"text":"Hi"'), api.received
}
