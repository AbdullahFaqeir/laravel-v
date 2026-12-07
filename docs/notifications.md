# Notifications

- [Introduction](#introduction)
- [Writing Notifications](#writing-notifications)
- [Sending Notifications](#sending-notifications)
    - [Queueing Notifications](#queueing-notifications)
    - [On-Demand Notifications](#on-demand-notifications)
- [Mail Notifications](#mail-notifications)
- [SMS Notifications](#sms-notifications)
- [Slack Notifications](#slack-notifications)
- [Custom Channels](#custom-channels)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

In addition to [sending email](mail.md), Laravel for V sends
notifications across delivery channels: email, text messages through
[SMS](sms.md), [Slack](slack.md), and channels that packages or your
application add. A notification describes what one recipient receives on
each channel, and every message for every recipient is built and checked
before any goes out.

<a name="writing-notifications"></a>
## Writing Notifications

A notification is a type with a `messages` method that builds what a
recipient receives:

```v
struct InvoicePaid {
	invoice int
}

fn (n InvoicePaid) messages(user &models.User) !notification.Messages {
	return notification.Messages{
		mail:     mail.Message{
			subject: 'Invoice #${n.invoice} is paid'
			view:    'mails.invoice-paid'
			data:    mail.data({
				'invoice': n.invoice
			})
		}
		channels: [notification.Message(sms.Text{
			body: 'Invoice #${n.invoice} is paid.'
		})]
	}
}
```

`mail` goes to the recipient's `mail_address()`; each message in
`channels` goes to the channel registered for its type.

<a name="sending-notifications"></a>
## Sending Notifications

```v
notification.send(r, InvoicePaid{7}, [user])!
notification.send_all(r, WeeklyDigest{}, users)!
```

`send` takes a list of recipients. A message no channel sends, or a
recipient that can't receive a channel, fails the send with a message
saying what is missing.

<a name="queueing-notifications"></a>
### Queueing Notifications

```v
notification.queue(r, InvoicePaid{7}, [user])!
notification.on_queue('notifications').delay(time.minute).queue(r, InvoicePaid{7}, [user])!
```

Email goes through the mail queue; a channel's message is written as
JSON, encrypted with `APP_KEY`, and sent by the
`laravel.notification.deliver` job, tried three times. A queued
notification sent inside a transaction waits for the commit.

<a name="on-demand-notifications"></a>
### On-Demand Notifications

To notify someone who isn't a model, give their routes:

```v
notification.send(r, Deployed{}, [notification.routes({
	'mail': notification.Route(mail.addr('ops@example.com'))
})])!
```

<a name="mail-notifications"></a>
## Mail Notifications

`Messages.mail` is any [mailable](mail.md#writing-mailables). Don't give
it recipients of its own: it goes to the notifiable.

<a name="sms-notifications"></a>
## SMS Notifications

A notifiable with an `sms_number()` method receives the `sms.Text`
messages of its notifications. See [SMS](sms.md).

<a name="slack-notifications"></a>
## Slack Notifications

A notifiable with a `slack_route()` method receives the `slack.Message`
messages of its notifications. See [Slack](slack.md).

<a name="custom-channels"></a>
## Custom Channels

`notification.channel[N, R, M]` makes a channel: `N` is what a recipient
implements to receive it (usually an interface), `R` its route and `M` the
message type:

```v
pub interface DiscordNotifiable {
	discord_webhook_url() string
}

pub struct DiscordMessage {
pub:
	text string
}

pub fn discord_channel() notification.Channel {
	return notification.channel[DiscordNotifiable, string, DiscordMessage]('discord',
		fn (n DiscordNotifiable) string {
		return n.discord_webhook_url()
	}, fn (ctx context.Context, webhook_url string, message DiscordMessage) ! {
		httpclient.json(message).post(ctx, webhook_url)!
	})
}
```

Register it in `notification_channels`, or a package's
`app.notification_channels`. A message type with a `validate` method is
checked before anything is sent; a route of the zero value skips the
channel for that recipient.

<a name="testing"></a>
## Testing

`notificationtest.new` records notifications in place of sending them:

```v
fn test_paid_invoices_notify_the_customer() {
	client := tests.new(laraveltest.Setup{})
	notifications := notificationtest.new(client.context())

	client.post('/invoices/7/pay', {})

	notifications.assert_sent_to[InvoicePaid, models.User](customer)
	notifications.assert_sent_matching[InvoicePaid](fn (s notificationtest.Sent[InvoicePaid]) bool {
		return s.notification.invoice == 7
	})
}
```

`assert_sent_times`, `assert_not_sent_to` and `assert_nothing_sent` check
the rest, and queued notifications are recorded once their transaction
commits.
