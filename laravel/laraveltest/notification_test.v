// Notifications in an application, as the Go port's notificationtest and
// queued_notifications tests check them: the fake, the mail fake, and
// queued deliveries on SQLite.
module laraveltest

import context
import math
import sync
import laravel
import laravel.config
import laravel.console
import laravel.db
import laravel.db.sqlite
import laravel.mail
import laravel.mailtest
import laravel.notification
import laravel.notificationtest
import laravel.queue
import laravel.routing
import laravel.web

struct NoteUser {
	id    int
	email string
}

fn (u &NoteUser) mail_address() mail.Address {
	return mail.Address{
		email: u.email
	}
}

struct InvoicePaidNote {
	invoice int
}

fn (n InvoicePaidNote) messages(_ &NoteUser) !notification.Messages {
	return notification.Messages{
		mail: mail.Message{
			subject: 'Invoice #${n.invoice} is paid'
			text:    'Thanks.'
		}
	}
}

struct InvoiceOverdueNote {}

fn (n InvoiceOverdueNote) messages(_ &NoteUser) !notification.Messages {
	return notification.Messages{
		mail: mail.Message{
			subject: 'Invoice overdue'
			text:    'Please pay.'
		}
	}
}

const note_users = {
	'1': &NoteUser{1, 'taylor@laravel.com'}
	'2': &NoteUser{2, 'abigail@laravel.com'}
}

fn note_routes(mut route routing.Router, _ &config.Config) {
	route.post('/users/{user}/pay', fn (mut r web.Request) web.Response {
		customer := note_users[r.path_value('user')] or { return web.no_content() }
		notification.send(r, InvoicePaidNote{7}, [customer]) or { return web.fail(err) }
		return web.no_content()
	})
	route.post('/broken', fn (mut r web.Request) web.Response {
		notification.send(r, InvoicePaidNote{7}, [&NoteUser{
			email: 'taylor at laravel.com'
		}]) or { return web.fail(err) }
		return web.no_content()
	})
}

fn note_client() &Client {
	return new(laravel.Options{
		root:   '/nonexistent-laravel-root'
		routes: laravel.Routes{
			api: note_routes
		}
	}, Setup{})
}

fn test_the_notification_fake_keeps_email_from_the_mail_fake() {
	client := note_client()
	emails := mailtest.new(client.context())
	notifications := notificationtest.new(client.context())

	client.post('/api/users/1/pay', {}).assert_no_content()

	notifications.assert_sent_times[InvoicePaidNote](1)
	emails.assert_nothing_sent()
}

fn test_without_the_notification_fake_email_reaches_the_mail_fake() {
	client := note_client()
	emails := mailtest.new(client.context())

	client.post('/api/users/1/pay', {}).assert_no_content()

	emails.assert_sent_matching(fn (_ mail.Message, email &mail.Email) bool {
		return email.has_to('taylor@laravel.com') && email.subject == 'Invoice #7 is paid'
	})
}

fn test_the_fake_records_what_a_handler_sent() {
	client := note_client()
	notifications := notificationtest.new(client.context())

	client.post('/api/users/1/pay', {}).assert_no_content()

	notifications.assert_sent[InvoicePaidNote]()
	notifications.assert_sent_to[InvoicePaidNote, &NoteUser](&NoteUser{1, 'taylor@laravel.com'})
	notifications.assert_sent_to_matching(note_users['1'] or { panic('no user') }, fn (sent notificationtest.Sent[InvoicePaidNote]) bool {
		message := sent.mailable[mail.Message]() or { return false }
		email := sent.mail or { return false }
		return sent.notification.invoice == 7 && email.subject == 'Invoice #7 is paid'
			&& message.text == 'Thanks.'
	})
	notifications.assert_not_sent_to[InvoicePaidNote, &NoteUser](note_users['2'] or {
		panic('no user')
	})
	notifications.assert_sent_times[InvoicePaidNote](1)
	notifications.assert_not_sent[InvoiceOverdueNote]()
}

@[heap]
struct Failures {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	list []string
}

fn (mut f Failures) add(message string) {
	f.mu.lock()
	f.list << message
	f.mu.unlock()
}

fn test_failing_assertions_list_what_was_sent() {
	client := note_client()
	mut notifications := notificationtest.new(client.context())
	mut failures := &Failures{}
	notifications.report_to(fn [mut failures] (message string) {
		failures.add(message)
	})
	taylor := note_users['1'] or { panic('no user') }
	abigail := note_users['2'] or { panic('no user') }

	client.post('/api/users/1/pay', {}).assert_no_content()

	notifications.assert_sent_to[InvoicePaidNote, &NoteUser](abigail)
	notifications.assert_not_sent_to[InvoicePaidNote, &NoteUser](taylor)
	notifications.assert_sent_times[InvoicePaidNote](2)
	notifications.assert_sent[InvoiceOverdueNote]()
	notifications.assert_nothing_sent()
	notifications.assert_sent_matching(fn (sent notificationtest.Sent[InvoicePaidNote]) bool {
		return sent.queued
	})
	notifications.assert_sent_to_matching(taylor, fn (sent notificationtest.Sent[InvoicePaidNote]) bool {
		return sent.notification.invoice == 8
	})

	assert failures.list.len == 7, '${failures.list.len} assertions failed, want 7: ${failures.list}'
	for failure in failures.list {
		assert failure.contains('laraveltest.InvoicePaidNote by mail to taylor@laravel.com: "Invoice #7 is paid"'), "the failure ${failure} doesn't list the recorded notification"
	}
	assert failures.list[0] == 'no laraveltest.InvoicePaidNote was sent to the &laraveltest.NoteUser\nrecorded notifications:\n\tlaraveltest.InvoicePaidNote by mail to taylor@laravel.com: "Invoice #7 is paid"'
}

fn test_the_fake_still_renders_every_message() {
	client := note_client()
	notifications := notificationtest.new(client.context())

	client.post('/api/broken', {}).assert_status(500)

	notifications.assert_nothing_sent()
}

interface Chatter {
	chat_room() string
}

struct ChatPost {
	text string
	// score is NaN in a post that JSON can't write, so it can't be queued.
	score f64
}

struct ChatRoom {
	room  string
	email string
}

fn (c &ChatRoom) chat_room() string {
	return c.room
}

fn (c &ChatRoom) mail_address() mail.Address {
	return mail.Address{
		email: c.email
	}
}

struct UnqueueableChat {}

fn (n UnqueueableChat) messages(_ &ChatRoom) !notification.Messages {
	return notification.Messages{
		channels: [notification.Message(ChatPost{
			text:  'hi'
			score: math.nan()
		})]
	}
}

// UnencodableOption is a transport option without a json_value method,
// which can't be queued. (The Go port's test attaches a file from an
// fs.FS, which V has no counterpart for.)
struct UnencodableOption {}

fn (o UnencodableOption) transport_option() string {
	return 'unencodable'
}

struct UnqueueableMail {}

fn (n UnqueueableMail) messages(_ &ChatRoom) !notification.Messages {
	return notification.Messages{
		mail: mail.Message{
			subject: 'Report'
			text:    'Attached.'
			options: [mail.TransportOption(UnencodableOption{})]
		}
	}
}

fn chat_channel() notification.Channel {
	return notification.channel[Chatter, string, ChatPost]('chat', fn (c Chatter) string {
		return c.chat_room()
	}, fn (_ context.Context, _ string, _ ChatPost) ! {})
}

fn unqueueable_check[T](n T, want string) {
	room := &ChatRoom{'ops', 'ops@laravel.com'}
	options := laravel.Options{
		root:                  '/nonexistent-laravel-root'
		notification_channels: [chat_channel()]
	}
	real := new(options, Setup{})
	mut without := ''
	notification.queue(real.context(), n, [room]) or { without = err.msg() }
	assert without.contains(want), 'queueing ${typeof[T]().name} without the fake returned ${without}, want an error that says ${want}'

	client := new(options, Setup{})
	notifications := notificationtest.new(client.context())
	mut with := ''
	notification.queue(client.context(), n, [room]) or { with = err.msg() }
	assert with == without, 'queueing ${typeof[T]().name} with the fake returned ${with}, want ${without}'
	notifications.assert_nothing_sent()
}

fn test_the_fake_refuses_a_queued_message_that_cant_be_queued() {
	unqueueable_check(UnqueueableChat{}, "the chat message can't be queued")
	unqueueable_check(UnqueueableMail{}, "the email can't be queued")
}

// Queued notifications.

struct Member {
	name  string
	email string
	room  string
}

fn (m Member) mail_address() mail.Address {
	return mail.Address{
		name:  m.name
		email: m.email
	}
}

fn (m Member) chat_room() string {
	return m.room
}

// ChatRejected is a chat service's refusal, which retrying can't fix when
// it's permanent.
struct ChatRejected {
	Error
	for_good bool
}

fn (e ChatRejected) msg() string {
	return 'the chat service rejected the message'
}

fn (e ChatRejected) permanent() bool {
	return e.for_good
}

// ChatService keeps what its channel posts, or fails with err.
@[heap]
struct ChatService {
	err ?IError
mut:
	mu    &sync.Mutex = sync.new_mutex()
	posts []string
}

fn (mut s ChatService) channel() notification.Channel {
	return notification.channel[Chatter, string, ChatPost]('chat', fn (c Chatter) string {
		return c.chat_room()
	}, fn [mut s] (_ context.Context, room string, post ChatPost) ! {
		s.mu.lock()
		defer {
			s.mu.unlock()
		}
		if err := s.err {
			return err
		}
		s.posts << '${room}: ${post.text}'
	})
}

fn (mut s ChatService) all() []string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.posts.clone()
}

struct DeployFinished {
	version string
}

fn (n DeployFinished) messages(m Member) !notification.Messages {
	return notification.Messages{
		mail:     mail.Message{
			subject: 'Deployed ${n.version}'
			text:    'Hi ${m.name}'
		}
		channels: [notification.Message(ChatPost{
			text: '${n.version} deployed for ${m.name}'
		})]
	}
}

const team = [Member{'Taylor', 'taylor@laravel.com', 'ops'},
	Member{'Abigail', 'abigail@laravel.com', 'web'}]

fn note_queue_options(env map[string]string) laravel.Options {
	mut all := {
		'APP_ENV':          'testing'
		'APP_NAME':         'Queued'
		'QUEUE_CONNECTION': 'database'
		'APP_KEY':          'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
	}
	for k, v in env {
		all[k] = v
	}
	return laravel.Options{
		root:       '/nonexistent-laravel-root'
		drivers:    [sqlite.driver]
		migrations: [
			db.Migration{
				name: '0001_01_01_000002_create_jobs_table'
				run:  queue.create_tables
			},
		]
		env:        all
	}
}

@[heap]
struct NoteOutbox {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	emails []&mail.Email
}

fn (mut o NoteOutbox) send(_ context.Context, email &mail.Email) ! {
	o.mu.lock()
	o.emails << email
	o.mu.unlock()
}

fn (mut o NoteOutbox) all() []&mail.Email {
	o.mu.lock()
	defer {
		o.mu.unlock()
	}
	return o.emails.clone()
}

fn queued_notification_client(mut emails NoteOutbox, mut chat ChatService, env map[string]string) &Client {
	return new(laravel.Options{
		...note_queue_options(env)
		mailers:               {
			'log': mail.Transport(emails)
		}
		notification_channels: [chat.channel()]
	}, refresh_database: true)
}

struct JobRow {
	queue   string
	payload string
}

fn test_a_queued_notification_queues_a_job_for_each_notifiable_and_channel() {
	mut emails, mut chat := &NoteOutbox{}, &ChatService{}
	client := queued_notification_client(mut emails, mut chat, {})

	notification.on_queue('notifications').queue(client.context(), DeployFinished{'v2'},
		team)!
	assert emails.all().len == 0 && chat.all().len == 0, 'queue sent the notification at once'
	rows := db.table('jobs').order_by('id').get[JobRow](client.context())!
	assert rows.len == 4, 'queue pushed ${rows.len} jobs, want one for each of 2 notifiables on 2 channels'
	for row in rows {
		assert row.queue == 'notifications', 'a job went to the ${row.queue} queue, want notifications'
		for plain in ['v2 deployed', 'taylor@laravel.com', '"ops"'] {
			assert !row.payload.contains(plain), "a job's payload holds ${plain} in plain text: ${row.payload}"
		}
	}
	assert rows[1].payload.contains('"channel":"chat"'), "the chat job doesn't name its channel: ${rows[1].payload}"

	client.command('queue:work --stop-when-empty --queue=notifications').assert_successful()
	mut posts := chat.all()
	posts.sort()
	assert posts == ['ops: v2 deployed for Taylor', 'web: v2 deployed for Abigail']
	sent := emails.all()
	assert sent.len == 2 && sent.any(it.has_to('abigail@laravel.com') && it.text == 'Hi Abigail'), 'the worker sent ${sent.len} emails, want one to each member'
	client.assert_database_count('jobs', 0)
}

fn test_a_queued_notification_fails_for_good_only_when_the_channel_says_so() {
	for permanent in [true, false] {
		mut chat := &ChatService{
			err: ChatRejected{
				for_good: permanent
			}
		}
		mut emails := &NoteOutbox{}
		client := queued_notification_client(mut emails, mut chat, {})

		notification.queue(client.context(), DeployFinished{'v2'}, [team[0]])!
		client.command('queue:work --stop-when-empty').assert_successful()

		client.assert_database_count('failed_jobs', if permanent { 1 } else { 0 })
		// The email went; the chat job failed or waits to retry.
		client.assert_database_count('jobs', if permanent { 0 } else { 1 })
	}
}

fn test_each_channels_queued_messages_go_to_its_queue_unless_the_notification_names_one() {
	mut chat := &ChatService{}
	client := new(laravel.Options{
		...note_queue_options({
			'MAIL_QUEUE': 'mail'
		})
		notification_channels: [chat.channel().on_queue('chat')]
	}, refresh_database: true)
	queues := fn [client] () []string {
		names := db.table('jobs').order_by('id').pluck[string](client.context(), 'queue') or {
			panic(err)
		}
		db.table('jobs').delete(client.context()) or { panic(err) }
		return names
	}

	notification.queue(client.context(), DeployFinished{'v1'}, [team[0]])!
	assert queues() == ['mail', 'chat']

	notification.on_queue('urgent').queue(client.context(), DeployFinished{'v1'}, [
		team[0],
	])!
	assert queues() == ['urgent', 'urgent']
}

struct NotifyCheck {}

fn (d NotifyCheck) name() string {
	return 'dispatch:check'
}

fn (d NotifyCheck) description() string {
	return 'Send a notification'
}

fn (d NotifyCheck) run(ctx context.Context, mut _ console.Console) ! {
	notification.send(ctx, DeployFinished{'v3'}, [team[1]])!
}

fn test_the_notification_fake_records_queued_notifications() {
	mut chat := &ChatService{}
	client := new(laravel.Options{
		root:                  '/nonexistent-laravel-root'
		notification_channels: [chat.channel()]
		commands:              [console.Command(NotifyCheck{})]
	}, Setup{})
	fake := notificationtest.new(client.context())

	notification.delay(60_000_000_000).queue(client.context(), DeployFinished{'v2'}, [
		team[0],
	])!
	client.command('dispatch:check').assert_successful()

	fake.assert_sent_to_matching(team[0], fn (sent notificationtest.Sent[DeployFinished]) bool {
		email := sent.mail or { return false }
		return sent.queued && sent.notification.version == 'v2' && email.subject == 'Deployed v2'
	})
	fake.assert_sent_to_matching(team[1], fn (sent notificationtest.Sent[DeployFinished]) bool {
		return !sent.queued && sent.notification.version == 'v3'
	})
	assert chat.all().len == 0, 'the fake let the chat channel post ${chat.all()}'
}

fn test_the_fakes_record_what_a_transaction_queues_only_once_it_commits() {
	mut chat := &ChatService{}
	client := new(laravel.Options{
		...note_queue_options({
			'QUEUE_CONNECTION': 'sync'
		})
		notification_channels: [chat.channel()]
	}, refresh_database: true)
	emails := mailtest.new(client.context())
	notifications := notificationtest.new(client.context())
	queue_all := fn (ctx context.Context, version string) ! {
		mail.to(mail.addr('taylor@laravel.com')).queue(ctx, mail.Message{
			subject: 'Shipped'
			text:    'Shipped.'
		})!
		notification.queue(ctx, DeployFinished{version}, [team[0]])!
	}

	db.transaction(client.context(), fn [queue_all] (ctx context.Context) ! {
		queue_all(ctx, 'v1')!
		return error('the deploy failed')
	}) or { assert err.msg() == 'the deploy failed' }
	emails.assert_nothing_sent()
	notifications.assert_nothing_sent()

	db.transaction(client.context(), fn [queue_all] (ctx context.Context) ! {
		queue_all(ctx, 'v2')!
	})!
	emails.assert_queued_times[mail.Message](1)
	notifications.assert_sent_to_matching(team[0], fn (sent notificationtest.Sent[DeployFinished]) bool {
		return sent.queued && sent.notification.version == 'v2'
	})
}
