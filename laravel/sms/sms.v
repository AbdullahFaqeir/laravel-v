// Module sms sends text messages, as the Go port's sms package does:
//
//	sms.to('+15555550123').send(r, 'Your code is 913642')!
//	sms.use('alerts').to(number).delay(5 * time.minute).queue(ctx, 'Your order shipped.')!
//
// SMS_SENDER picks the default sender: log, which logs messages without
// sending them, telnyx, or one config.sms.senders adds.
module sms

import context
import sync
import time
import laravel.config
import laravel.db
import laravel.log
import laravel.queue
import laravel.tracing

// Sender sends text messages, such as Telnyx or a test's fake.
pub interface Sender {
mut:
	send(ctx context.Context, message Message) !
}

// QueueRecorder is a sender that records queued messages itself, in place
// of queueing them, as smstest's fake does.
pub interface QueueRecorder {
mut:
	record_queued(ctx context.Context, message QueuedMessage) !
}

// QueuedMessage is a message on its way to the queue, and where and when
// it goes.
pub struct QueuedMessage {
	Message
pub:
	// sender names the sender that sends it.
	sender string
	// connection names the queue connection; empty is the default one.
	connection string
	// queue names the queue on that connection; empty is its default.
	queue string
	// delay is how long the message waits before a worker may send it.
	delay time.Duration
}

// QueueFunc queues a message, given as JSON. laravel.new gives
// queue_delivery.
pub type QueueFunc = fn (ctx context.Context, message QueuedMessage, encoded string) !

@[params]
pub struct Options {
pub:
	config config.SMS
	queue  ?QueueFunc
	logger &log.Logger = unsafe { nil }
}

// Texter sends text messages. Each option returns a new one, so one can be
// kept and reused.
pub struct Texter {
	app       &Texts = unsafe { nil }
	name      string
	to        string
	from      string
	placement Placement
}

struct Placement {
	connection string
	queue      string
	delay      time.Duration
}

// Texts is an application's senders, its settings and the fake a test
// installs.
@[heap]
pub struct Texts {
	config config.SMS
	queue  ?QueueFunc
	logger &log.Logger = unsafe { nil }
mut:
	senders map[string]Sender
	mu      &sync.Mutex = sync.new_mutex()
	fake    ?Sender
}

// new builds an application's texter: the log and telnyx senders and those
// config.sms.senders adds, sending through SMS_SENDER's. It returns the
// problem when SMS_SENDER names no sender.
pub fn new(opts Options) (Texter, []string) {
	cfg := opts.config
	logger := if isnil(opts.logger) { log.default_logger() } else { opts.logger }
	mut senders := map[string]Sender{}
	senders['log'] = Sender(LogSender{
		logger: logger
	})
	senders['telnyx'] = Sender(Telnyx{
		settings: cfg.telnyx
	})
	for name, settings in cfg.senders {
		senders[name] = Sender(Telnyx{
			settings: settings
		})
	}
	t := Texter{
		app:  &Texts{
			config:  cfg
			senders: senders
			queue:   opts.queue
			logger:  logger
		}
		name: if cfg.sender != '' { cfg.sender } else { 'log' }
	}
	mut problems := []string{}
	if t.name !in senders {
		problems << 'laravel: SMS_SENDER is set to ${go_quote(t.name)}, which isn\'t a sender: use one of ${names(senders)}'
	}
	return t, problems
}

fn names(senders map[string]Sender) string {
	mut list := senders.keys()
	list.sort()
	return list.join(', ')
}

// to returns a texter for the application ctx carries, sending to number,
// a phone number in E.164 form such as +15555550123.
pub fn to(number string) Texter {
	return Texter{}.to(number)
}

// use returns a texter for the application ctx carries, sending through
// the sender called name.
pub fn use(name string) Texter {
	return Texter{}.use(name)
}

// to returns the texter, sending to number.
pub fn (t Texter) to(number string) Texter {
	return Texter{
		...t
		to: number
	}
}

// use returns the texter, sending through the sender called name.
pub fn (t Texter) use(name string) Texter {
	return Texter{
		...t
		name: name
	}
}

// from returns the texter, sending from a number, short code or sender ID
// in place of the sender's.
pub fn (t Texter) from(from string) Texter {
	return Texter{
		...t
		from: from
	}
}

// on_connection returns the texter, queueing on the queue connection
// called name.
pub fn (t Texter) on_connection(name string) Texter {
	return Texter{
		...t
		placement: Placement{
			...t.placement
			connection: name
		}
	}
}

// on_queue returns the texter, queueing on the queue called name.
pub fn (t Texter) on_queue(name string) Texter {
	return Texter{
		...t
		placement: Placement{
			...t.placement
			queue: name
		}
	}
}

// delay returns the texter, holding queued messages for d before a worker
// sends them.
pub fn (t Texter) delay(d time.Duration) Texter {
	return Texter{
		...t
		placement: Placement{
			...t.placement
			delay: d
		}
	}
}

// bind returns the texter bound to the application ctx carries. It panics
// for a ctx without one.
fn (t Texter) bind(ctx context.Context, function string) Texter {
	if !isnil(t.app) {
		return t
	}
	app := texter_of(ctx) or {
		panic(function +
			" needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
	}
	return Texter{
		...t
		app:  app.app
		name: if t.name == '' { app.name } else { t.name }
	}
}

// fake makes sender take every message the application sends, in place of
// its senders, as smstest.new does. It returns false, and changes nothing,
// when a fake is there already.
pub fn (t Texter) fake(sender Sender) bool {
	mut app := t.app
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	if _ := app.fake {
		return false
	}
	app.fake = sender
	return true
}

// sender is the sender the texter sends through, or the fake.
fn (t Texter) sender() Sender {
	mut app := t.app
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	found := app.senders[t.name] or {
		panic('sms: there\'s no sender named ${go_quote(t.name)}: use one of ${names(app.senders)}')
	}
	if fake := app.fake {
		return fake
	}
	return found
}

fn (t Texter) faked() ?Sender {
	mut app := t.app
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	return app.fake
}

// send sends text now. It fails when the number isn't in E.164 form, the
// text is empty, or the sender fails.
pub fn (t Texter) send(ctx context.Context, text string) ! {
	t.bind(ctx, 'sms.send').send_with_id(ctx, '', text)!
}

fn (t Texter) send_with_id(ctx context.Context, id string, text string) ! {
	mut sender := t.sender()
	message := t.message(id, text)!
	t.deliver_message(ctx, t.name, mut sender, message)!
}

// queue queues text for a queue worker to send, encrypted with APP_KEY. It
// waits for the transaction ctx is in, if any, to commit. It fails when the
// message is invalid, as send does.
pub fn (t Texter) queue(ctx context.Context, text string) ! {
	b := t.bind(ctx, 'sms.queue')
	mut sender := b.sender()
	message := b.message('', text)!
	queued := QueuedMessage{
		Message:    message
		sender:     b.name
		connection: if b.placement.connection != '' {
			b.placement.connection
		} else {
			b.app.config.queue_connection
		}
		queue:      if b.placement.queue != '' { b.placement.queue } else { b.app.config.queue }
		delay:      b.placement.delay
	}
	if mut sender is QueueRecorder {
		mut recorder := sender
		db.after_commit(ctx, fn [mut recorder, queued] (ctx context.Context) ! {
			recorder.record_queued(ctx, queued)!
		})!
		return
	}
	push := b.app.queue or { return error('sms: queue needs Options.queue, which laravel.new sets') }
	push(ctx, queued, message.json())!
}

// deliver sends a queued message, as JSON, through the sender called
// sender, or the fake. Queue workers call it.
pub fn (t Texter) deliver(ctx context.Context, sender string, encoded string) ! {
	message := decode_message(encoded) or {
		return error("sms: the queued message doesn't decode: ${err.msg()}")
	}
	mut found := t.app.senders[sender] or {
		return error('sms: there\'s no sender named ${go_quote(sender)} to send a queued message: use one of ${names(t.app.senders)}')
	}
	if fake := t.faked() {
		found = fake
	}
	t.deliver_message(ctx, sender, mut found, message)!
}

// message is a checked message: from the texter's number, the sender's or
// SMS_FROM, with a new ID unless it has one.
fn (t Texter) message(id string, text string) !Message {
	mut from := t.from
	if from == '' {
		from = t.app.config.from
		settings := t.app.config.senders[t.name] or { config.Telnyx{} }
		if t.name in t.app.config.senders && settings.from != '' {
			from = settings.from
		} else if t.name == 'telnyx' && t.app.config.telnyx.from != '' {
			from = t.app.config.telnyx.from
		}
	}
	return check(Message{
		id:   if id != '' { id } else { queue.new_id() }
		from: from
		to:   t.to
		text: text
	})
}

fn (t Texter) deliver_message(ctx context.Context, name string, mut sender Sender, message Message) ! {
	sctx, mut span := start_send(ctx, name, sender, message)
	sender.send(sctx, message) or {
		if mut s := span {
			s.end(err)
		}
		return err
	}
	t.app.logger.debug(sctx, 'SMS sent', log.attr('sender', name), log.attr('id', message.id))
	if mut s := span {
		s.end(none)
	}
}

// start_send starts the sms.send span, which names the sender and the
// message's ID but not its number or text.
fn start_send(ctx context.Context, name string, sender Sender, message Message) (context.Context, ?tracing.Span) {
	mut tracer := tracing.tracer_of(ctx) or { return ctx, none }
	sctx, span := tracer.start(ctx, 'sms.send', .client, time.now(), [
		tracing.Attr{'sms.sender', name},
		tracing.Attr{'sms.driver', driver_name(sender)},
		tracing.Attr{'sms.message.id', message.id},
	])
	return tracing.with_span(sctx, span), span
}

// Provider is a sender that names its provider for its span.
pub interface Provider {
	provider() string
}

fn driver_name(sender Sender) string {
	if sender is LogSender {
		return 'log'
	}
	if sender is Telnyx {
		return 'telnyx'
	}
	if sender is Provider {
		return sender.provider()
	}
	return sender.type_name()
}

const texter_key = 'laravel.sms.texter'

// with_texter returns a copy of ctx that carries the application's texter.
// Laravel calls it when it builds the application.
pub fn with_texter(ctx context.Context, texter Texter) context.Context {
	return context.with_value(ctx, texter_key, context.Any(&Texter{
		...texter
	}))
}

// texter_of returns the texter of the application ctx carries.
pub fn texter_of(ctx context.Context) ?Texter {
	if value := ctx.value(texter_key) {
		if value is &Texter {
			return *value
		}
	}
	return none
}

// go_quote quotes s as Go's %q does for the strings these messages show.
fn go_quote(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for c in s.bytes() {
		match c {
			`"`, `\\` {
				out << `\\`
				out << c
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			`\r` {
				out << `\\`
				out << `r`
			}
			0 {
				out << '\\x00'.bytes()
			}
			else {
				out << c
			}
		}
	}
	out << `"`
	return out.bytestr()
}
