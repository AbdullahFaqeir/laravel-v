// The Go port's notification tests.
module notification

import context
import laravel.config
import laravel.mail

struct User {
	name  string
	email string
	room  string
}

fn (u &User) mail_address() mail.Address {
	if u.email == '' {
		return mail.Address{}
	}
	return mail.Address{
		name:  u.name
		email: u.email
	}
}

fn (u &User) chat_room() string {
	return u.room
}

struct ChatMessage {
	text string
}

fn (m ChatMessage) validate() ! {
	if m.text.len > 20 {
		return error('a chat message holds at most 20 characters')
	}
}

interface ReceivesChat {
	chat_room() string
}

struct Delivered {
	channel string
	to      string
	text    string
}

// Outbox records what each channel delivered, in order.
@[heap]
struct Outbox {
	fail string
mut:
	delivered []Delivered
}

fn (mut o Outbox) send(_ context.Context, email &mail.Email) ! {
	o.delivered << Delivered{'mail', email.to[0].email, email.subject}
}

fn (mut o Outbox) notifier() &Notifier {
	mailers, _ := mail.new(
		config:     &config.Config{
			mail: config.Mail{
				mailer: 'log'
			}
		}
		transports: {
			'log': mail.Transport(o)
		}
	)
	chat := channel[ReceivesChat, string, ChatMessage]('chat', fn (n ReceivesChat) string {
		return n.chat_room()
	}, fn [mut o] (_ context.Context, room string, message ChatMessage) ! {
		if room == o.fail {
			return error('the chat service is down')
		}
		o.delivered << Delivered{'chat', room, message.text}
	})
	notifier, problems := new(mailer: mailers.mailer(), channels: [chat])
	assert problems == []
	return notifier
}

struct InvoicePaid {
	id int
}

fn (n InvoicePaid) messages(u &User) !Messages {
	if u.name == '' {
		return error('the user has no name')
	}
	return Messages{
		mail:     mail.Message{
			subject: 'Invoice #${n.id} is paid'
			text:    'Thanks.'
		}
		channels: [Message(ChatMessage{
			text: '#${n.id} paid by ${u.name}'
		})]
	}
}

fn test_send_delivers_each_channel_to_each_notifiable() {
	mut out := &Outbox{}
	taylor := &User{'Taylor', 'taylor@laravel.com', 'general'}
	abigail := &User{'Abigail', 'abigail@laravel.com', 'billing'}

	out.notifier().send(context.background(), InvoicePaid{7}, [taylor, abigail])!

	assert out.delivered == [
		Delivered{'mail', 'taylor@laravel.com', 'Invoice #7 is paid'},
		Delivered{'chat', 'general', '#7 paid by Taylor'},
		Delivered{'mail', 'abigail@laravel.com', 'Invoice #7 is paid'},
		Delivered{'chat', 'billing', '#7 paid by Abigail'},
	]
}

fn test_send_skips_channels_the_notifiable_has_no_route_for() {
	mut out := &Outbox{}
	no_email := &User{
		name: 'Taylor'
		room: 'general'
	}
	no_room := &User{
		name:  'Abigail'
		email: 'abigail@laravel.com'
	}

	out.notifier().send(context.background(), InvoicePaid{7}, [no_email, no_room])!

	assert out.delivered == [
		Delivered{'chat', 'general', '#7 paid by Taylor'},
		Delivered{'mail', 'abigail@laravel.com', 'Invoice #7 is paid'},
	]
}

fn test_send_builds_every_message_before_sending_any() {
	cases := {
		"a notifiable's messages fails":          &User{
			email: 'nameless@laravel.com'
		}
		"a package channel's message is invalid": &User{
			name: 'Someone with a long name'
			room: 'general'
		}
		"an email's address is invalid":          &User{
			name:  'Abigail'
			email: 'abigail at laravel.com'
		}
	}
	for name, second in cases {
		mut out := &Outbox{}
		first := &User{'Taylor', 'taylor@laravel.com', 'general'}
		out.notifier().send(context.background(), InvoicePaid{7}, [first, second]) or {
			assert out.delivered.len == 0, '${name}: delivered ${out.delivered} before the error'
			continue
		}
		assert false, '${name}: send succeeded, want an error'
	}
}

fn test_a_provider_failure_stops_the_send_and_keeps_what_was_sent() {
	mut out := &Outbox{
		fail: 'billing'
	}
	taylor := &User{'Taylor', 'taylor@laravel.com', 'general'}
	abigail := &User{'Abigail', 'abigail@laravel.com', 'billing'}
	nuno := &User{'Nuno', 'nuno@laravel.com', 'design'}

	out.notifier().send(context.background(), InvoicePaid{7}, [taylor, abigail, nuno]) or {
		assert err.msg().contains('the chat service is down'), err.msg()
		assert err.msg() == 'notification: notification.InvoicePaid on chat: the chat service is down'
		assert out.delivered == [
			Delivered{'mail', 'taylor@laravel.com', 'Invoice #7 is paid'},
			Delivered{'chat', 'general', '#7 paid by Taylor'},
			Delivered{'mail', 'abigail@laravel.com', 'Invoice #7 is paid'},
		]
		return
	}
	assert false, 'send succeeded, want the chat service\'s error'
}

struct Deployed {}

fn (d Deployed) messages(_ Routes) !Messages {
	return Messages{
		mail:     mail.Message{
			subject: 'Deployed'
			text:    'Deployed.'
		}
		channels: [Message(ChatMessage{
			text: 'Deployed'
		})]
	}
}

fn test_routes_send_on_demand_to_the_channels_they_name() {
	mut out := &Outbox{}
	ops := routes({
		'mail': Route(mail.Address{
			email: 'ops@laravel.com'
		})
	})

	out.notifier().send(context.background(), Deployed{}, [ops])!

	assert out.delivered == [Delivered{'mail', 'ops@laravel.com', 'Deployed'}]
}

fn test_new_rejects_channels_that_share_a_name_or_message_type() {
	send := fn (_ context.Context, _ string, _ ChatMessage) ! {}
	send_other := fn (_ context.Context, _ string, _ string) ! {}
	room := fn (n ReceivesChat) string {
		return n.chat_room()
	}

	_, problems := new(
		channels: [
			channel[ReceivesChat, string, ChatMessage]('chat', room, send),
			channel[ReceivesChat, string, string]('chat', room, send_other),
			channel[ReceivesChat, string, ChatMessage]('other-chat', room, send),
			channel[ReceivesChat, string, string]('mail', room, send_other),
		]
	)

	all := problems.join('\n')
	for want in ['two channels are named "chat"', '"chat" and "other-chat" both send',
		'two channels are named "mail"'] {
		assert all.contains(want), 'the problems are ${problems}, want one that says ${want}'
	}
}

struct Page {
	page string
}

struct Pager {}

fn (p Pager) messages(_ &User) !Messages {
	return Messages{
		channels: [Message(Page{'up'})]
	}
}

// The Go port panics here; V returns the error.
fn test_a_message_no_channel_sends_fails_with_the_fix() {
	mut out := &Outbox{}
	out.notifier().send(context.background(), Pager{}, [&User{
		name: 'Taylor'
	}]) or {
		assert err.msg().contains('no channel sends Page'), err.msg()
		return
	}
	assert false
}

struct Team {
	name string
}

struct TeamNews {}

fn (t TeamNews) messages(_ Team) !Messages {
	return Messages{
		channels: [Message(ChatMessage{'hi'})]
	}
}

fn test_a_notifiable_that_cant_receive_a_channel_fails() {
	mut out := &Outbox{}
	out.notifier().send(context.background(), TeamNews{}, [Team{'web'}]) or {
		assert err.msg().contains("can't receive the chat channel: implement notification.ReceivesChat"), err.msg()
		return
	}
	assert false
}

fn test_a_queued_message_for_a_channel_that_is_gone_fails() {
	notifier, _ := new()

	notifier.deliver(context.background(), 'chat', '{}') or {
		assert err.msg().contains('there\'s no channel named "chat"'), err.msg()
		return
	}
	assert false
}

fn test_send_all_and_queue_all_accept_value_lists() {
	mut out := &Outbox{}
	notifier := out.notifier()
	users := [User{
		name:  'Taylor'
		email: 'taylor@laravel.com'
	}, User{
		name:  'Abigail'
		email: 'abigail@laravel.com'
	}]

	notifier.send_all(context.background(), InvoicePaid{42}, users)!

	assert out.delivered.len == 2
}

fn test_a_queued_delivery_reads_back_what_encode_wrote() {
	mut out := &Outbox{}
	notifier := out.notifier()
	ch := notifier.app.channels['chat'] or { panic('no chat channel') }

	data := ch.encode(Route('ops'), Message(ChatMessage{'Deployed'}))!
	assert data == '{"route":"ops","message":{"text":"Deployed"}}'
	notifier.deliver(context.background(), 'chat', data)!

	assert out.delivered == [Delivered{'chat', 'ops', 'Deployed'}]
}

struct Recorded {
mut:
	sent []Sent
}

fn (mut r Recorded) record(sent Sent) {
	r.sent << sent
}

fn test_sent_compares_recipients_by_route_and_describes_itself() {
	mut out := &Outbox{}
	notifier := out.notifier()
	mut recorded := &Recorded{}
	assert notifier.fake(recorded)
	assert !notifier.fake(&Recorded{})
	taylor := &User{'Taylor', 'taylor@laravel.com', 'general'}

	notifier.send(context.background(), InvoicePaid{7}, [taylor])!

	assert out.delivered.len == 0
	assert recorded.sent.len == 1
	sent := recorded.sent[0]
	assert sent.to(Notifiable(&User{'T', 'taylor@laravel.com', 'general'})) == false
	assert sent.to(Notifiable(&User{'Taylor', 'taylor@laravel.com', 'general'}))
	assert !sent.to(Notifiable(&User{'Taylor', 'taylor@laravel.com', 'billing'}))
	assert sent.str() == 'notification.InvoicePaid by mail to "Taylor" <taylor@laravel.com>: "Invoice #7 is paid" and chat to general: notification.ChatMessage{ text: \'#7 paid by Taylor\' }'
}
