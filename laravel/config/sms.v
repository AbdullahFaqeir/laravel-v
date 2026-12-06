module config

import time

// SMS holds the settings of text messages: the default sender, the number
// they're sent from, and Telnyx's credentials.
pub struct SMS {
pub mut:
	// sender names the default sender, from SMS_SENDER: log, which logs
	// messages without sending them, telnyx, or one senders adds. log by
	// default.
	sender string = 'log'
	// from is the number, short code or sender ID messages are sent from,
	// from SMS_FROM, unless a sender or a message gives its own.
	from string
	// queue_connection names the queue connection of queued messages, from
	// SMS_QUEUE_CONNECTION; the default one when it's empty.
	queue_connection string
	// queue names the queue of queued messages, from SMS_QUEUE; the
	// connection's own when it's empty.
	queue string
	// telnyx holds the settings of the telnyx sender.
	telnyx Telnyx
	// senders are more Telnyx senders by name, such as another account
	// for on-call alerts. sms_from_env leaves it empty for the application
	// to fill:
	//
	//	cfg.sms.senders = {
	//		'alerts': config.Telnyx{key: env.string('TELNYX_ALERTS_KEY', ''), from: '+15555550150'}
	//	}
	senders map[string]Telnyx
}

// Telnyx holds the settings of a sender that sends through Telnyx's
// messaging API, which needs from, messaging_profile_id, or both.
pub struct Telnyx {
pub mut:
	// key is the API key, from TELNYX_KEY, or TELNYX_API_KEY when
	// TELNYX_KEY is unset.
	key string
	// messaging_profile_id is the messaging profile messages are sent
	// with, from TELNYX_MESSAGING_PROFILE_ID. Without from, Telnyx picks a
	// number of the profile's.
	messaging_profile_id string
	// from is this sender's number, short code or sender ID, in place of
	// SMS.from. A message's own number comes first.
	from string
	// endpoint replaces Telnyx's API address, https://api.telnyx.com.
	endpoint string
	// timeout limits one request to Telnyx; zero is 10 seconds.
	timeout time.Duration
}

fn sms_from_env(env &Env) SMS {
	key := env.string('TELNYX_KEY', '')
	api_key := env.string('TELNYX_API_KEY', '')
	return SMS{
		sender:           env.string('SMS_SENDER', 'log').to_lower()
		from:             env.string('SMS_FROM', '')
		queue_connection: env.string('SMS_QUEUE_CONNECTION', '')
		queue:            env.string('SMS_QUEUE', '')
		telnyx:           Telnyx{
			key:                  if key != '' { key } else { api_key }
			messaging_profile_id: env.string('TELNYX_MESSAGING_PROFILE_ID', '')
		}
	}
}
