# SMS

- [Introduction](#introduction)
- [Configuration](#configuration)
- [Sending Messages](#sending-messages)
- [Queueing Messages](#queueing-messages)
- [SMS Notifications](#sms-notifications)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

`laravel.sms` sends text messages through Telnyx, or a sender of your
own. Numbers are normalized to E.164 and checked, and each message has an
ID that Telnyx gets as its idempotency key, so a retried message is sent
once.

<a name="configuration"></a>
## Configuration

| Variable | What it sets |
| --- | --- |
| `SMS_SENDER` | `log` (the default) or `telnyx` |
| `SMS_FROM` | The number messages come from |
| `TELNYX_KEY`, `TELNYX_MESSAGING_PROFILE_ID` | Telnyx's credentials |
| `SMS_QUEUE_CONNECTION`, `SMS_QUEUE` | Where queued messages go |

The `log` sender logs who a message is to at the info level, and its text
only at debug.

<a name="sending-messages"></a>
## Sending Messages

```v
sms.to('+15555550123').send(r, 'Your code is 913642')!
sms.use('alerts').to(user.phone).from('+15555550000').send(r, 'Disk is full.')!
```

A message's number wins over its sender's, which wins over `SMS_FROM`.

<a name="queueing-messages"></a>
## Queueing Messages

```v
sms.to(user.phone).delay(5 * time.minute).queue(r, 'Your order shipped.')!
```

Queued messages are encrypted with `APP_KEY`, and fail for good only when
Telnyx refuses them for good.

<a name="sms-notifications"></a>
## SMS Notifications

A notifiable with an `sms_number` method receives the `sms.Text` messages
of its notifications:

```v
pub fn (u User) sms_number() string {
	return u.phone
}

fn (n OrderShipped) messages(_ &models.User) !notification.Messages {
	return notification.Messages{
		channels: [notification.Message(sms.Text{
			body: 'Your order shipped.'
		})]
	}
}
```

<a name="testing"></a>
## Testing

```v
texts := smstest.new(client.context())
// ...
texts.assert_sent_times(1)
```

`assert_sent`, `assert_queued` and `assert_nothing_sent` check the rest.
