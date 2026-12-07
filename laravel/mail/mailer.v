module mail

import context
import sync
import time
import laravel.config
import laravel.foundation
import laravel.log
import laravel.str
import laravel.tracing

// Mailers are an application's mailers: its transports by name, its
// default mailer and sender, and the fake a test installs.
@[heap]
pub struct Mailers {
	from         Address
	default_name string
	base_path    string
	disks        ?DiskOpener
	// queue_connection and queue are where queued email goes:
	// MAIL_QUEUE_CONNECTION and MAIL_QUEUE.
	queue_connection string
	queue            string
	logger       &log.Logger = unsafe { nil }
mut:
	transports map[string]Transport
	mu         &sync.Mutex = sync.new_mutex()
	fake       ?Transport
}

// Options are what new builds an application's mailers from.
@[params]
pub struct Options {
pub:
	config     &config.Config = unsafe { nil }
	transports map[string]Transport
	logger     &log.Logger = unsafe { nil }
	// base_path is the application's root, which relative attachments
	// are read from.
	base_path string
	// disks opens the application's disks for attachments made with
	// attach_disk. Without it, they fail.
	disks ?DiskOpener
}

const default_failover = ['resend', 'ses']

// new builds an application's mailers from its transports, with the
// failover mailer added, and returns the problems it finds: a
// config.mail.failover entry or MAIL_MAILER that names no mailer.
pub fn new(opts Options) (&Mailers, []string) {
	cfg := if isnil(opts.config) { &config.Config{} } else { opts.config }
	logger := if isnil(opts.logger) { log.default_logger() } else { opts.logger }
	mut transports := opts.transports.clone()
	mut problems := []string{}
	mut order := cfg.mail.failover.clone()
	if 'failover' !in transports && order.len == 0
		&& default_failover.all(it in transports) {
		order = default_failover.clone()
	}
	if order.len > 0 {
		mut failover := Failover{
			logger: logger
		}
		for name in order {
			if name !in transports || name == 'failover' {
				problems << 'mail: the failover mailer names ${go_quote(name)}, which isn\'t a mailer: use one of ${names(transports)}'
				continue
			}
			failover.mailers << NamedTransport{
				name:      name
				transport: transports[name] or { continue }
			}
		}
		transports['failover'] = failover
	}
	if cfg.mail.mailer !in transports {
		problems << 'laravel: MAIL_MAILER is set to ${go_quote(cfg.mail.mailer)}, which isn\'t a mailer: use one of ${names(transports)}'
	}
	return &Mailers{
		transports:   transports
		from:         Address{
			name:  cfg.mail.from_name
			email: cfg.mail.from_address
		}
		default_name: cfg.mail.mailer
		base_path:    opts.base_path
		disks:        opts.disks
		queue_connection: cfg.mail.queue_connection
		queue:        cfg.mail.queue
		logger:       logger
	}, problems
}

fn names(transports map[string]Transport) string {
	mut list := transports.keys()
	list.sort()
	return list.join(', ')
}

// mailer returns a mailer bound to these mailers, which sends through the
// default mailer without an application's context.
pub fn (m &Mailers) mailer() Mailer {
	return Mailer{
		app:  m
		name: m.default_name
	}
}

// fake makes transport take every email the application sends, in place
// of its mailers, as mailtest.new does. It returns false, and changes
// nothing, when a fake is there already.
pub fn (mut m Mailers) fake(transport Transport) bool {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	if _ := m.fake {
		return false
	}
	m.fake = transport
	return true
}

fn (mut m Mailers) transport(name string) Transport {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	if fake := m.fake {
		return fake
	}
	return m.transports[name] or { panic('mail: there is no mailer named ${go_quote(name)}') }
}

const mailers_key = 'laravel.mail.mailers'

// with_mailers returns a copy of ctx that carries the application's
// mailers. Laravel calls it when it builds the application.
pub fn with_mailers(ctx context.Context, mailers &Mailers) context.Context {
	return context.with_value(ctx, mailers_key, context.Any(mailers))
}

// mailers_of returns the mailers of the application ctx carries.
pub fn mailers_of(ctx context.Context) ?&Mailers {
	found := ctx.value(mailers_key) or { return none }
	if found is &Mailers {
		return found
	}
	return none
}

// Mailer sends email through one of the application's mailers, to the
// recipients it adds. Its methods return a new Mailer, so one can be kept
// and reused:
//
//	mail.to(order.customer).cc(mail.addr('sales@acme.test')).send(ctx, OrderShipped{order})!
pub struct Mailer {
	app        &Mailers = unsafe { nil }
	name       string
	to         []Address
	cc         []Address
	bcc        []Address
	connection string
	on_queue   string
	delay      time.Duration
}

// to returns a mailer that sends to recipients, through the default
// mailer.
pub fn to(recipients ...Recipient) Mailer {
	return Mailer{}.to(...recipients)
}

// use returns a mailer that sends through the mailer called name, such as
// resend, in place of the default one.
pub fn use(name string) Mailer {
	return Mailer{}.use(name)
}

// send renders a mailable and sends it to the recipients it names, through
// the default mailer. See Mailer.send.
pub fn send(ctx context.Context, mailable Mailable) ! {
	Mailer{}.bind(ctx, 'mail.send').send(ctx, mailable)!
}

// render renders a mailable as an email without sending it, such as to
// show it in a browser. See Mailer.render.
pub fn render(ctx context.Context, mailable Mailable) !&Email {
	return Mailer{}.bind(ctx, 'mail.render').render(ctx, mailable)!
}

// use returns the mailer, sending through the mailer called name. It
// panics when the mailer is bound to an application without one.
pub fn (m Mailer) use(name string) Mailer {
	c := Mailer{
		...m
		name: name
	}
	if !isnil(c.app) {
		c.check_name()
	}
	return c
}

// to returns the mailer with more recipients.
pub fn (m Mailer) to(recipients ...Recipient) Mailer {
	return Mailer{
		...m
		to: append_addresses(m.to, recipients)
	}
}

// cc returns the mailer with more recipients to copy.
pub fn (m Mailer) cc(recipients ...Recipient) Mailer {
	return Mailer{
		...m
		cc: append_addresses(m.cc, recipients)
	}
}

// bcc returns the mailer with more recipients to copy blindly.
pub fn (m Mailer) bcc(recipients ...Recipient) Mailer {
	return Mailer{
		...m
		bcc: append_addresses(m.bcc, recipients)
	}
}

fn append_addresses(addresses []Address, recipients []Recipient) []Address {
	mut out := addresses.clone()
	for recipient in recipients {
		out << recipient.mail_address()
	}
	return out
}

// bind returns the mailer bound to the application ctx carries. It panics
// for a ctx without one, and for a mailer name the application lacks.
fn (m Mailer) bind(ctx context.Context, function string) Mailer {
	if !isnil(m.app) {
		return m
	}
	app := mailers_of(ctx) or {
		panic(function +
			" needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
	}
	c := Mailer{
		...m
		app:  app
		name: if m.name == '' { app.default_name } else { m.name }
	}
	c.check_name()
	return c
}

fn (m Mailer) check_name() {
	if m.name !in m.app.transports {
		panic('mail: there\'s no mailer named ${go_quote(m.name)}: use one of ${names(m.app.transports)}')
	}
}

// send renders a mailable and sends it at once. The recipients are the
// message's own and the mailer's. It fails when the email has no
// recipients, an address isn't valid, the view fails to render, or the
// transport fails.
pub fn (m Mailer) send(ctx context.Context, mailable Mailable) ! {
	b := m.bind(ctx, 'mail.Mailer.send')
	email := b.render(ctx, mailable)!
	b.send_email(ctx, email)!
}

// render renders a mailable as an email without sending it: its view as
// the HTML body, and as the text body, the text, the text view, or the
// text that the view's HTML gives. A message without from is sent from
// MAIL_FROM_ADDRESS and MAIL_FROM_NAME.
pub fn (m Mailer) render(ctx context.Context, mailable Mailable) !&Email {
	b := m.bind(ctx, 'mail.Mailer.render')
	id := str.uuid7()
	name := mailable.type_name()
	rctx, mut span := start_span(ctx, 'mail.render', .internal, [
		tracing.Attr{'mail.mailable', name},
		tracing.Attr{'mail.message.id', id},
	])
	email := b.render_email(rctx, mailable, id, name) or {
		end_span(mut span, err)
		return err
	}
	end_span(mut span, none)
	return email
}

fn (m Mailer) render_email(ctx context.Context, mailable Mailable, id string, name string) !&Email {
	message := mailable.build()
	mut email := &Email{
		id:            id
		mailable:      mailable
		mailable_name: name
		from:          message.from
		reply_to:      message.reply_to.clone()
		to:            concat(message.to, m.to)
		cc:            concat(message.cc, m.cc)
		bcc:           concat(message.bcc, m.bcc)
		subject:       message.subject
		text:          message.text
		attachments:   message.attachments.clone()
		headers:       message.headers.clone()
		tags:          message.tags.clone()
		options:       message.options.clone()
	}
	if email.from == Address{} {
		email.from = m.app.from
	}
	mut inline := message.inline.keys()
	inline.sort()
	for content_id in inline {
		image := message.inline[content_id] or { continue }
		email.attachments << Attachment{
			...image
			content_id: content_id
		}
	}
	m.open(mut email)!
	email.check()!
	email.from = email.from.ascii()
	email.reply_to = email.reply_to.map(it.ascii())
	email.to = email.to.map(it.ascii())
	email.cc = email.cc.map(it.ascii())
	email.bcc = email.bcc.map(it.ascii())
	m.bodies(ctx, message, mut email)!
	return email
}

fn concat(a []Address, b []Address) []Address {
	mut out := a.clone()
	out << b
	return out
}

fn (m Mailer) bodies(ctx context.Context, message Message, mut email Email) ! {
	email.html = message.html
	if message.view != '' {
		email.html = m.render_view(ctx, message, .mail)!
	}
	if email.text != '' {
	} else if message.text_view != '' {
		email.text = trim_space(m.render_view(ctx, message, .text)!)
	} else if message.view != '' {
		email.text = text_from_html(m.render_view(ctx, message, .mail_text)!)
	} else if email.html != '' {
		email.text = text_from_html(email.html)
	}
}

fn (m Mailer) render_view(ctx context.Context, message Message, format foundation.ViewFormat) !string {
	app := foundation.app_from(ctx) or {
		return error("mail: the context carries no application, so the email's view can't render")
	}
	app_views := app.views or {
		return error("mail: the application has no views, so the email's view can't render")
	}
	name := if format == .text { message.text_view } else { message.view }
	return app_views.render(ctx, foundation.ViewCall{
		name:   name
		data:   message.data
		format: format
	}) or { return error("mail: the email's view failed to render: ${err.msg()}") }
}

// send_email sends an email that render rendered, through the mailer.
pub fn (m Mailer) send_email(ctx context.Context, email &Email) ! {
	b := m.bind(ctx, 'mail.Mailer.send_email')
	if email.to.len + email.cc.len + email.bcc.len == 0 {
		return error('mail: the email has no recipients: add them with to, or in the message')
	}
	mut bound := &Email{
		...email
		attachments: email.attachments.clone()
	}
	b.open(mut bound)!
	mut app := b.app
	mut transport := app.transport(b.name)
	sctx, mut span := start_span(ctx, 'mail.send', .client, [
		tracing.Attr{'mail.mailer', b.name},
		tracing.Attr{'mail.transport', transport_name(transport)},
		tracing.Attr{'mail.message.id', bound.id},
		tracing.int_attr('mail.recipients', bound.to.len + bound.cc.len + bound.bcc.len),
	])
	transport.send(sctx, bound) or {
		end_span(mut span, err)
		return SendError{
			mailer: b.name
			cause:  err
		}
	}
	// Logged inside the span, which records it as an event.
	b.app.logger.debug(sctx, 'mail sent', log.attr('mailer', b.name), log.attr('id', bound.id),
		log.attr('mailable', bound.mailable_name))
	end_span(mut span, none)
}

// open readies the email's attachments to be read: relative files from the
// application's root, and uploads into memory.
fn (m Mailer) open(mut email Email) ! {
	for i, attachment in email.attachments {
		email.attachments[i] = attachment.bind(m.app.base_path, m.app.disks)!
	}
}

fn start_span(ctx context.Context, name string, kind tracing.Kind, attrs []tracing.Attr) (context.Context, ?tracing.Span) {
	mut tracer := tracing.child(ctx) or { return ctx, none }
	sctx, span := tracer.start(ctx, name, kind, time.now(), attrs)
	return tracing.with_span(sctx, span), span
}

fn end_span(mut span ?tracing.Span, failed ?IError) {
	if mut s := span {
		s.end(failed)
	}
}

// Provider is a transport that names the email provider it sends
// through, such as resend, for its spans.
pub interface Provider {
	provider() string
}

// transport_name names a transport for its span: log and failover for
// this module's, the provider a Provider names, and the type's name for
// another's.
fn transport_name(transport Transport) string {
	if transport is Provider {
		return transport.provider()
	}
	name := transport.type_name().trim_left('&')
	return match name.all_after_last('.') {
		'LogTransport' { 'log' }
		'Failover' { 'failover' }
		else { name.all_after_last('.') }
	}
}
