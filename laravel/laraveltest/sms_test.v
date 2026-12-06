// Text messages in an application, as the Go port's sms/sms_test.go and
// queued_sms_test.go check them.
module laraveltest

import context
import sync
import time
import laravel
import laravel.config
import laravel.db
import laravel.db.sqlite
import laravel.httpclienttest
import laravel.log
import laravel.notification
import laravel.notificationtest
import laravel.queue
import laravel.queuetest
import laravel.sms
import laravel.smstest
import laravel.tracing

fn test_numbers_normalize_to_e164_and_national_or_malformed_numbers_fail() {
	for number, want in {
		'+15555550123':      '+15555550123'
		'+1 (555) 555-0123': '+15555550123'
		'+44 20.7946.0958':  '+442079460958'
		'+6834002':          '+6834002'
	} {
		got := sms.normalize(number) or { panic('normalize(${number}): ${err}') }
		assert got == want, number
	}
	for number in ['555-0123', '15555550123', '+0155555501', '+123456', '+1234567890123456',
		'+1555555012x', '+1555\n5550123', ''] {
		if got := sms.normalize(number) {
			assert false, 'normalize(${number}) = ${got}, want an error'
		}
	}
}

fn telnyx_app(change fn (mut cfg config.Config)) &Client {
	return new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn [change] (mut cfg config.Config, mut _ config.Env) {
			cfg.sms.sender = 'telnyx'
			cfg.sms.telnyx.key = 'KEY_TEST'
			if change != unsafe { nil } {
				change(mut cfg)
			}
		}
	})
}

// SmsCustomer receives texts at phone.
struct SmsCustomer {
	phone string
}

fn (c SmsCustomer) sms_number() string {
	return c.phone
}

// SmsPage sends a text of its own.
struct SmsPage {
	text sms.Text
}

fn (n SmsPage) messages(_ SmsCustomer) !notification.Messages {
	return notification.Messages{
		channels: [notification.Message(n.text)]
	}
}

struct SmsOrderShipped {
	order int
}

fn (n SmsOrderShipped) messages(_ SmsCustomer) !notification.Messages {
	return notification.Messages{
		channels: [notification.Message(sms.Text{
			body: 'Order #${n.order} has shipped.'
		})]
	}
}

fn test_the_messages_number_wins_over_the_senders_and_the_senders_over_sms_from() {
	client := telnyx_app(fn (mut cfg config.Config) {
		cfg.sms.from = '+15555550100'
		cfg.sms.senders = {
			'alerts': config.Telnyx{
				key:                  'KEY_ALERTS'
				from:                 '+15555550150'
				messaging_profile_id: 'profile-alerts'
			}
		}
	})
	telnyx := httpclienttest.new(client.context())
	ctx := client.context()

	sms.to('+15555550123').send(ctx, 'default')!
	sms.use('alerts').to('+15555550123').send(ctx, 'alerts')!
	sms.use('alerts').to('+15555550123').from('Acme').send(ctx, 'own')!
	notification.send(ctx, SmsPage{sms.Text{
		body:   'notified'
		sender: 'alerts'
	}}, [SmsCustomer{'+15555550123'}])!
	notification.queue(ctx, SmsPage{sms.Text{
		body:   'queued'
		sender: 'alerts'
		from:   'Acme'
	}}, [SmsCustomer{'+15555550123'}])!

	mut got := []string{}
	for req in telnyx.sent() {
		data := req.data()
		profile := if 'messaging_profile_id' in data { data['messaging_profile_id'] } else { '<nil>' }
		got << '${data['text']} ${data['from']} ${profile} ${req.header.get('Authorization')}'
	}
	assert got == [
		'default +15555550100 <nil> Bearer KEY_TEST',
		'alerts +15555550150 profile-alerts Bearer KEY_ALERTS',
		'own Acme profile-alerts Bearer KEY_ALERTS',
		'notified +15555550150 profile-alerts Bearer KEY_ALERTS',
		'queued Acme profile-alerts Bearer KEY_ALERTS',
	]
}

fn test_invalid_messages_and_missing_settings_fail_before_telnyx_is_called() {
	client := telnyx_app(unsafe { nil })
	telnyx := httpclienttest.new(client.context())
	without_key := telnyx_app(fn (mut cfg config.Config) {
		cfg.sms.telnyx.key = ''
	})
	telnyx_without_key := httpclienttest.new(without_key.context())
	ctx := client.context()
	no_key := without_key.context()

	failures := [
		failure_of(fn [ctx] () ! {
			sms.to('555-0123').send(ctx, 'Hi')!
		}),
		failure_of(fn [ctx] () ! {
			sms.to('+15555550123').send(ctx, '')!
		}),
		failure_of(fn [ctx] () ! {
			sms.to('+15555550123').from('Ac\x00me').send(ctx, 'Hi')!
		}),
		failure_of(fn [ctx] () ! {
			sms.to('+15555550123').send(ctx, 'Hi')!
		}),
		failure_of(fn [no_key] () ! {
			sms.to('+15555550123').from('Acme').send(no_key, 'Hi')!
		}),
	]
	wants := ['E.164', 'no text', 'sender ID', 'SMS_FROM or TELNYX_MESSAGING_PROFILE_ID', 'TELNYX_KEY']
	for i, want in wants {
		assert failures[i].contains(want), 'the send returned ${failures[i]}, want an error that says ${want}'
	}
	telnyx.assert_nothing_sent()
	telnyx_without_key.assert_nothing_sent()
}

fn failure_of(send fn () !) string {
	send() or { return err.msg() }
	return ''
}

// SmsLogs keeps what a logger writes.
struct SmsLogs {
mut:
	mu   sync.Mutex
	text string
}

fn (mut l SmsLogs) write(buf []u8) !int {
	l.mu.lock()
	l.text += buf.bytestr()
	l.mu.unlock()
	return buf.len
}

fn test_the_log_sender_logs_the_text_only_at_debug() {
	for level in [log.level_info, log.level_debug] {
		mut written := &SmsLogs{}
		client := new(laravel.Options{
			root:   '/nonexistent-laravel-root'
			logger: log.new(log.new_text_handler(written, level: level))
		})
		sms.to('+15555550123').send(client.context(), 'Your code is 913642')!

		logged := written.text
		assert logged.contains('msg="SMS logged" id=') && logged.contains('to=+15555550123'), logged
		assert logged.contains('913642') == (level == log.level_debug), 'at ${level}: ${logged}'
	}
}

// SmsSpans records spans.
@[heap]
struct SmsSpans {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	spans []&SmsSpan
}

@[heap]
struct SmsSpan {
	name string
	kind tracing.Kind
mut:
	attrs  map[string]string
	failed string
	ended  bool
}

fn (mut s SmsSpan) set(attr tracing.Attr) {
	s.attrs[attr.key] = attr.value
}

fn (mut s SmsSpan) end(failed ?IError) {
	s.ended = true
	if e := failed {
		s.failed = e.msg()
	}
}

fn (mut t SmsSpans) start(ctx context.Context, name string, kind tracing.Kind, _ time.Time, attrs []tracing.Attr) (context.Context, tracing.Span) {
	mut span := &SmsSpan{
		name: name
		kind: kind
	}
	for a in attrs {
		span.attrs[a.key] = a.value
	}
	t.mu.lock()
	t.spans << span
	t.mu.unlock()
	return ctx, span
}

fn (mut t SmsSpans) named(name string) ?&SmsSpan {
	for s in t.spans {
		if s.name == name {
			return s
		}
	}
	return none
}

fn test_a_send_is_a_span_with_the_messages_id_but_not_its_number_or_text() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
	})
	mut spans := &SmsSpans{}
	ctx := tracing.with_tracer(client.context(), tracing.Tracer(spans))

	sms.to('+15555550123').send(ctx, 'Your code is 913642')!

	send := spans.named('sms.send') or { panic('no sms.send span') }
	assert send.kind == .client && send.ended && send.failed == ''
	assert send.attrs['sms.sender'] == 'log' && send.attrs['sms.driver'] == 'log'
		&& send.attrs['sms.message.id'].len == 36 && send.attrs.len == 3, 'sms.send has attributes ${send.attrs}, want the sender, its driver, and the message\'s ID alone'
}

// A Telnyx send puts the ID Telnyx gave the message on its span.
fn test_a_telnyx_send_records_the_providers_message_id() {
	client := telnyx_app(fn (mut cfg config.Config) {
		cfg.sms.from = '+15555550100'
	})
	mut telnyx := httpclienttest.new(client.context())
	telnyx.respond('api.telnyx.com/*', httpclienttest.json({
		'data': {
			'id': 'telnyx_msg_789'
		}
	}))
	mut spans := &SmsSpans{}
	ctx := tracing.with_tracer(client.context(), tracing.Tracer(spans))

	sms.to('+15555550123').send(ctx, 'Hi')!

	send := spans.named('sms.send') or { panic('no sms.send span') }
	assert send.attrs['sms.driver'] == 'telnyx'
	assert send.attrs['sms.provider.message_id'] == 'telnyx_msg_789', '${send.attrs}'
}

fn test_the_fake_records_sent_and_queued_messages_with_where_they_went() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
		env:  {
			'SMS_QUEUE': 'sms'
		}
	})
	texts := smstest.new(client.context())
	ctx := client.context()

	sms.to('+1 555 555 0123').send(ctx, 'Your code is 913642')!
	sms.use('telnyx').to('+15555550124').delay(5 * time.minute).queue(ctx, 'Your order shipped.')!
	if _ := sms.to('555-0123').send(ctx, 'Hi') {
		assert false, 'the fake sent to a national number, want the send to fail as a real one would'
	}

	texts.assert_sent_times(1)
	texts.assert_sent(fn (message sms.Message) bool {
		return message.to == '+15555550123' && message.text.contains('913642')
	})
	texts.assert_queued_times(1)
	texts.assert_queued(fn (message sms.QueuedMessage) bool {
		return message.to == '+15555550124' && message.sender == 'telnyx' && message.queue == 'sms'
			&& message.delay == 5 * time.minute
	})
}

// SmsFailures keeps the failures a fake reports.
@[heap]
struct SmsFailures {
mut:
	messages []string
}

fn test_the_fakes_failures_list_what_it_recorded() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
	})
	mut texts := smstest.new(client.context())
	mut recorder := &SmsFailures{}
	texts.report_to(fn [mut recorder] (message string) {
		recorder.messages << message
	})
	sms.to('+15555550123').send(client.context(), 'Hello')!

	texts.assert_nothing_sent()

	assert recorder.messages.len == 1 && recorder.messages[0].contains('sent to +15555550123: "Hello"'), '${recorder.messages}'
}

fn test_notifications_send_texts_to_each_notifiables_number() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
	})
	texts := smstest.new(client.context())

	notification.send(client.context(), SmsOrderShipped{42}, [SmsCustomer{'+15555550123'},
		SmsCustomer{}])!

	texts.assert_sent_times(1)
	texts.assert_sent(fn (message sms.Message) bool {
		return message.to == '+15555550123' && message.text == 'Order #42 has shipped.'
	})
}

fn test_the_notification_fake_records_texts() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
	})
	sent := notificationtest.new(client.context())

	notification.send(client.context(), SmsOrderShipped{42}, [SmsCustomer{'+15555550123'}])!

	sent.assert_sent_to_matching[SmsOrderShipped, SmsCustomer](SmsCustomer{'+15555550123'},
		fn (shipped notificationtest.Sent[SmsOrderShipped]) bool {
		text := shipped.message[sms.Text]() or { return false }
		return text.body == 'Order #42 has shipped.'
	})
}

struct SmsEmptyText {}

fn (n SmsEmptyText) messages(_ SmsCustomer) !notification.Messages {
	return notification.Messages{
		channels: [notification.Message(sms.Text{})]
	}
}

fn test_an_empty_notification_text_fails_before_anything_is_sent() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
	})
	texts := smstest.new(client.context())

	notification.send(client.context(), SmsEmptyText{}, [SmsCustomer{'+15555550123'}]) or {
		assert err.msg().contains('no text'), err.msg()
		texts.assert_nothing_sent()
		return
	}
	assert false, 'an empty text was sent'
}

fn sms_queue_client(change fn (mut cfg config.Config)) &Client {
	return new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		drivers:   [sqlite.driver]
		configure: fn [change] (mut cfg config.Config, mut _ config.Env) {
			cfg.sms.sender = 'telnyx'
			cfg.sms.telnyx.key = 'KEY_TEST'
			cfg.sms.from = '+15555550100'
			if change != unsafe { nil } {
				change(mut cfg)
			}
		}
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		env:       {
			'QUEUE_CONNECTION': 'database'
			'APP_KEY':          'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
		}
	}, refresh_database: true)
}

fn telnyx_created() httpclienttest.Response {
	return httpclienttest.json({
		'data': {
			'id': 'msg-1'
		}
	})
}

fn test_every_attempt_of_a_queued_notification_text_sends_the_same_idempotency_key() {
	client := sms_queue_client(unsafe { nil })
	jobs := queuetest.new(client.context(), queuetest.Options{})
	mut telnyx := httpclienttest.new(client.context())
	telnyx.respond('api.telnyx.com/*', httpclienttest.sequence(httpclienttest.status(503),
		telnyx_created()))

	notification.queue(client.context(), SmsOrderShipped{42}, [SmsCustomer{'+15555550123'}])!
	pushed := jobs.pushed[notification.DeliverNotification]()
	assert pushed.len == 1, 'pushed ${pushed.len} jobs, want 1'
	queuetest.attempt(client.context(), pushed[0].job, 1).assert_failed()
	queuetest.attempt(client.context(), pushed[0].job, 2).assert_succeeded()

	sent := telnyx.sent()
	assert sent.len == 2, 'Telnyx got ${sent.len} requests, want 2'
	key := sent[0].header.get('Idempotency-Key')
	assert key != '' && sent[1].header.get('Idempotency-Key') == key
}

fn test_delivering_a_queued_text_uses_the_installed_fake() {
	client := sms_queue_client(unsafe { nil })
	jobs := queuetest.new(client.context(), queuetest.Options{})
	telnyx := httpclienttest.new(client.context())

	sms.to('+15555550123').queue(client.context(), 'Your order shipped.')!
	pushed := jobs.pushed[sms.DeliverSMS]()
	assert pushed.len == 1, 'pushed ${pushed.len} jobs, want 1'

	texts := smstest.new(client.context())
	queuetest.attempt(client.context(), pushed[0].job, 1).assert_succeeded()

	telnyx.assert_nothing_sent()
	texts.assert_sent(fn (message sms.Message) bool {
		return message.to == '+15555550123' && message.text == 'Your order shipped.'
	})
}

fn test_a_queued_text_is_encrypted_and_the_worker_sends_it() {
	client := sms_queue_client(unsafe { nil })
	mut telnyx := httpclienttest.new(client.context())
	telnyx.respond('api.telnyx.com/*', telnyx_created())

	sms.to('+1 (555) 555-0123').queue(client.context(), 'Your sign-in code is 913642')!
	telnyx.assert_nothing_sent()
	payload := db.table('jobs').value[string](client.context(), 'payload')!
	for plain in ['913642', '5555550123'] {
		assert !payload.contains(plain), 'the job\'s payload holds ${plain} in plain text: ${payload}'
	}

	client.command('queue:work --stop-when-empty').assert_successful()
	telnyx.assert_sent(fn (req &httpclienttest.Request) bool {
		data := req.data()
		return req.url == 'https://api.telnyx.com/v2/messages'
			&& req.has_header('Authorization', 'Bearer KEY_TEST') && data['to'] == '+15555550123'
			&& data['from'] == '+15555550100' && data['text'] == 'Your sign-in code is 913642'
	})
	client.assert_database_count('jobs', 0)
}

fn test_a_queued_text_fails_for_good_only_when_telnyx_refuses_it_for_good() {
	for refusal in [['422', '40002', 'true'], ['409', '40321', 'true'],
		['409', '10036', 'false'], ['429', '10011', 'false'], ['503', '10016', 'false']] {
		client := sms_queue_client(unsafe { nil })
		mut telnyx := httpclienttest.new(client.context())
		telnyx.respond('api.telnyx.com/*', httpclienttest.json({
			'errors': [
				{
					'code':  refusal[1]
					'title': 'Refused'
				},
			]
		}).with_status(refusal[0].int()))

		sms.to('+15555550123').queue(client.context(), 'Hi')!
		client.command('queue:work --stop-when-empty').assert_successful()

		permanent := refusal[2] == 'true'
		client.assert_database_count('failed_jobs', if permanent { 1 } else { 0 })
		client.assert_database_count('jobs', if permanent { 0 } else { 1 })
		client.close()
	}
}

fn test_every_attempt_of_a_queued_text_sends_the_same_idempotency_key() {
	client := sms_queue_client(unsafe { nil })
	mut telnyx := httpclienttest.new(client.context())
	telnyx.respond('api.telnyx.com/*', httpclienttest.sequence(httpclienttest.status(503),
		telnyx_created()))
	jobs := queuetest.new(client.context(), queuetest.Options{})

	sms.to('+15555550123').on_queue('sms').queue(client.context(), 'Hi')!
	pushed := jobs.pushed[sms.DeliverSMS]()
	assert pushed.len == 1 && pushed[0].queue == 'sms', 'pushed ${pushed.len} jobs, want one job on the sms queue'
	queuetest.attempt(client.context(), pushed[0].job, 1).assert_failed()
	queuetest.attempt(client.context(), pushed[0].job, 2).assert_succeeded()

	sent := telnyx.sent()
	assert sent.len == 2, 'Telnyx got ${sent.len} requests, want 2'
	key := sent[0].header.get('Idempotency-Key')
	assert key != '' && sent[1].header.get('Idempotency-Key') == key
}

fn test_the_sms_sender_and_queue_connection_must_exist() {
	for env, want in {
		'SMS_SENDER':           'SMS_SENDER is set to "twilio"'
		'SMS_QUEUE_CONNECTION': 'SMS_QUEUE_CONNECTION is set to "missing"'
	} {
		value := if env == 'SMS_SENDER' { 'twilio' } else { 'missing' }
		laravel.new(laravel.Options{
			root:    '/nonexistent-laravel-root'
			testing: true
			env:     {
				env: value
			}
		}) or {
			assert err.msg().contains(want), err.msg()
			continue
		}
		assert false, 'laravel.new started with ${env}=${value}'
	}
}
