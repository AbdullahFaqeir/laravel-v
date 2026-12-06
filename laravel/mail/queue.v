module mail

import context
import encoding.base64
import time
import laravel.crypt
import laravel.db
import laravel.jinja
import laravel.jsontext
import laravel.queue as queues

// QueuedEmail is an email on its way to the queue: which mailer sends it,
// and where and when.
pub struct QueuedEmail {
pub:
	email      &Email
	mailer     string
	connection string
	queue      string
	delay      time.Duration
}

// QueueRecorder is a fake transport that records queued email in place of
// queueing it, as mailtest's does.
pub interface QueueRecorder {
mut:
	record_queued(ctx context.Context, email QueuedEmail) !
}

// on_connection returns the mailer, queueing email on the queue connection
// called name.
pub fn (m Mailer) on_connection(name string) Mailer {
	return Mailer{
		...m
		connection: name
	}
}

// on_queue returns the mailer, queueing email on the queue called name.
pub fn (m Mailer) on_queue(name string) Mailer {
	return Mailer{
		...m
		on_queue: name
	}
}

// delay returns the mailer, holding queued email for d before a worker
// sends it.
pub fn (m Mailer) delay(d time.Duration) Mailer {
	return Mailer{
		...m
		delay: d
	}
}

// queue renders a mailable now, in the context of the code that sends it,
// and queues it for a worker to send: on MAIL_QUEUE_CONNECTION and
// MAIL_QUEUE, or the queue's defaults. The queued email is encrypted with
// APP_KEY. A worker tries three times, 10 seconds and then a minute apart,
// and stops at a provider's refusal that sending again can't change.
pub fn queue(ctx context.Context, mailable Mailable) ! {
	Mailer{}.bind(ctx, 'mail.queue').queue(ctx, mailable)!
}

// queue renders a mailable and queues it: see the module function queue.
pub fn (m Mailer) queue(ctx context.Context, mailable Mailable) ! {
	b := m.bind(ctx, 'mail.Mailer.queue')
	email := b.render(ctx, mailable)!
	b.queue_email(ctx, email)!
}

// queue_email queues an email that render rendered.
pub fn (m Mailer) queue_email(ctx context.Context, email &Email) ! {
	b := m.bind(ctx, 'mail.Mailer.queue_email')
	if email.to.len + email.cc.len + email.bcc.len == 0 {
		return error('mail: the email has no recipients: add them with to, or in the message')
	}
	encoded := encode_email(email) or { return error("mail: the email can't be queued: ${err.msg()}") }
	queued := QueuedEmail{
		email:      email
		mailer:     b.name
		connection: first_of(b.connection, b.app.queue_connection)
		queue:      first_of(b.on_queue, b.app.queue)
		delay:      b.delay
	}
	mut app := b.app
	mut transport := app.transport(b.name)
	if mut transport is QueueRecorder {
		db.after_commit(ctx, fn [mut transport, queued] (ctx context.Context) ! {
			transport.record_queued(ctx, queued)!
		})!
		return
	}
	sealed := crypt.encrypt_string(ctx, encoded)!
	mut q := queues.from(ctx)
	if queued.connection != '' {
		q = q.connection(queued.connection)
	}
	q.on_queue(queued.queue).delay(queued.delay).dispatch(ctx, DeliverMail{
		mailer:   queued.mailer
		mailable: email.mailable_name
		email:    sealed
	})!
}

// check_queueable fails for an email that queue_email can't queue, such
// as one with a transport option that can't be written as JSON.
pub fn check_queueable(email &Email) ! {
	encode_email(email) or { return error("mail: the email can't be queued: ${err.msg()}") }
}

fn first_of(values ...string) string {
	for v in values {
		if v != '' {
			return v
		}
	}
	return ''
}

// DeliverMail is the job that sends a queued email: the mailer, the
// mailable's name, and the email, encrypted.
pub struct DeliverMail {
pub:
	mailer   string
	mailable string
	email    string
}

pub fn (j DeliverMail) job_name() string {
	return 'laravel.mail.deliver'
}

pub fn (j DeliverMail) job_options() queues.Options {
	return delivery_options
}

const delivery_options = queues.Options{
	tries:   3
	backoff: [10 * time.second, time.minute]
}

pub fn (j DeliverMail) handle(ctx context.Context) ! {
	encoded := crypt.decrypt_string(ctx, j.email) or {
		if err.msg() in [crypt.error_invalid_payload, crypt.error_invalid_mac, crypt.error_decrypt] {
			return queues.fail(err)
		}
		return err
	}
	email := decode_email(encoded) or { return queues.fail(err) }
	use(j.mailer).send_email(ctx, email) or { return settle(err) }
}

// delivery_job defines DeliverMail for the application's jobs.
pub fn delivery_job() queues.Definition {
	return queues.job[DeliverMail]()
}

// settle fails a delivery for good when the provider's refusal is
// permanent, and retries it otherwise.
fn settle(err IError) IError {
	if permanent(err) {
		return queues.fail(err)
	}
	return err
}

// permanent reports whether a provider refused an email for good. The
// failover mailer's error is permanent only when each mailer's is, since
// one that may still send the email is worth another try.
fn permanent(err IError) bool {
	if err is RejectedError {
		return err.permanent()
	}
	if err is SendError {
		return permanent(err.cause)
	}
	if err is FailoverError {
		return err.failures.len > 0 && err.failures.all(permanent(it.cause))
	}
	return false
}

// encode_email writes an email as the Go port's Email JSON.
fn encode_email(e &Email) !string {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('id'), jinja.from_str(e.id))
	if e.mailable_name != '' {
		m.insert(jinja.from_str('mailable'), jinja.from_str(e.mailable_name))
	}
	m.insert(jinja.from_str('from'), address_value(e.from))
	for key, list in {
		'reply_to': e.reply_to
		'to':       e.to
		'cc':       e.cc
		'bcc':      e.bcc
	} {
		if list.len > 0 {
			m.insert(jinja.from_str(key), jinja.from_seq(list.map(address_value(it))))
		}
	}
	for key, text in {
		'subject': e.subject
		'html':    e.html
		'text':    e.text
	} {
		if text != '' {
			m.insert(jinja.from_str(key), jinja.from_str(text))
		}
	}
	if e.attachments.len > 0 {
		mut files := []jinja.Value{}
		for a in e.attachments {
			files << attachment_value(a)!
		}
		m.insert(jinja.from_str('attachments'), jinja.from_seq(files))
	}
	if e.headers.len > 0 {
		m.insert(jinja.from_str('headers'), jsontext.value(e.headers))
	}
	if e.tags.len > 0 {
		m.insert(jinja.from_str('tags'), jsontext.value(e.tags))
	}
	if e.options.len > 0 {
		mut options := []jinja.Value{}
		for option in e.options {
			mut entry := jinja.new_value_map()
			entry.insert(jinja.from_str('name'), jinja.from_str(option.transport_option()))
			value := if option is EncodedOption {
				jinja.from_json(option.value)!
			} else if option is jsontext.Marshaler {
				option.json_value()
			} else {
				return error("the transport option ${option.transport_option()} can't be encoded: give it a json_value method")
			}
			entry.insert(jinja.from_str('value'), value)
			options << jinja.from_map(entry)
		}
		m.insert(jinja.from_str('options'), jinja.from_seq(options))
	}
	return jinja.marshal(jinja.from_map(m), jinja.MarshalOptions{})
}

fn address_value(a Address) jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('Name'), jinja.from_str(a.name))
	m.insert(jinja.from_str('Email'), jinja.from_str(a.email))
	return jinja.from_map(m)
}

fn attachment_value(a Attachment) !jinja.Value {
	if a.files != none && a.disk == '' {
		return error("mail: the attachment ${a.name()} reads from a mail.Files, which can't be encoded: attach it with attach_disk, attach_file or attach_data")
	}
	mut m := jinja.new_value_map()
	if a.data.len > 0 {
		m.insert(jinja.from_str('data'), jinja.from_str(base64.encode(a.data)))
	}
	for key, text in {
		'file':         a.file
		'disk':         a.disk
		'url':          a.url
		'name':         a.name
		'content_type': a.content_type
		'content_id':   a.content_id
	} {
		if text != '' {
			m.insert(jinja.from_str(key), jinja.from_str(text))
		}
	}
	return jinja.from_map(m)
}

// decode_email reads an email that encode_email wrote.
fn decode_email(data string) !&Email {
	v := jinja.from_json(data)!
	if v.kind() != .map {
		return error("mail: a queued email couldn't be read")
	}
	mut options := []TransportOption{}
	for option in items(get(v, 'options')) {
		options << EncodedOption{
			name:  text_of(get(option, 'name'))
			value: jinja.marshal(get(option, 'value'), jinja.MarshalOptions{})!
		}
	}
	mut attachments := []Attachment{}
	for a in items(get(v, 'attachments')) {
		attachments << Attachment{
			data:         base64.decode(text_of(get(a, 'data')))
			file:         text_of(get(a, 'file'))
			disk:         text_of(get(a, 'disk'))
			url:          text_of(get(a, 'url'))
			name:         text_of(get(a, 'name'))
			content_type: text_of(get(a, 'content_type'))
			content_id:   text_of(get(a, 'content_id'))
		}
	}
	return &Email{
		id:            text_of(get(v, 'id'))
		mailable_name: text_of(get(v, 'mailable'))
		from:          address_of(get(v, 'from'))
		reply_to:      items(get(v, 'reply_to')).map(address_of(it))
		to:            items(get(v, 'to')).map(address_of(it))
		cc:            items(get(v, 'cc')).map(address_of(it))
		bcc:           items(get(v, 'bcc')).map(address_of(it))
		subject:       text_of(get(v, 'subject'))
		html:          text_of(get(v, 'html'))
		text:          text_of(get(v, 'text'))
		attachments:   attachments
		headers:       strings_of(get(v, 'headers'))
		tags:          strings_of(get(v, 'tags'))
		options:       options
	}
}

fn get(v jinja.Value, key string) jinja.Value {
	if v.kind() != .map {
		return jinja.none_value
	}
	return v.get_item(jinja.from_str(key)) or { jinja.none_value }
}

fn text_of(v jinja.Value) string {
	return v.as_str() or { '' }
}

fn items(v jinja.Value) []jinja.Value {
	if v.kind() != .seq {
		return []
	}
	mut out := []jinja.Value{}
	n := v.len() or { 0 }
	for i in 0 .. n {
		out << v.get_item(jinja.from_i64(i)) or { continue }
	}
	return out
}

fn address_of(v jinja.Value) Address {
	return Address{
		name:  text_of(get(v, 'Name'))
		email: text_of(get(v, 'Email'))
	}
}

fn strings_of(v jinja.Value) map[string]string {
	mut out := map[string]string{}
	if v.kind() != .map {
		return out
	}
	for key in v.try_iter() or { return out } {
		k := key.as_str() or { continue }
		out[k] = text_of(get(v, k))
	}
	return out
}

// EncodedOption is a transport option read back from a queued email, which
// Email.option reads into its type.
pub struct EncodedOption {
pub:
	name  string
	value string
}

pub fn (o EncodedOption) transport_option() string {
	return o.name
}

// OptionReader is a transport option that reads itself back from the JSON
// its json_value wrote, so it survives the queue.
pub interface OptionReader {
	read_option(value jinja.Value) !TransportOption
}
