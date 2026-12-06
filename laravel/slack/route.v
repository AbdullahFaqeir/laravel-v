module slack

import context
import time
import laravel.config
import laravel.foundation
import laravel.httpclient
import laravel.jinja
import laravel.log
import laravel.notification

// Route is where a notification's Slack message goes: a channel, posted
// with the route's bot token or SLACK_BOT_TOKEN, or an incoming webhook.
pub struct Route {
pub:
	channel string @[json: 'channel'; omitempty]
	// token is the bot token of a workspace the app was installed in.
	token string @[json: 'token'; omitempty]
	// webhook is an incoming webhook's URL, which posts to its channel.
	webhook string @[json: 'webhook'; omitempty]
}

// str leaves the token and the webhook's URL out, since they're secrets.
pub fn (r Route) str() string {
	if r.webhook != '' {
		return 'webhook [redacted]'
	}
	if r.token != '' {
		return r.channel + ' with token [redacted]'
	}
	return r.channel
}

// Notifiable is what receives Slack messages from notifications: its route,
// or an empty one to send it none.
pub interface Notifiable {
	slack_route() Route
}

// channel is the slack notification channel: it posts each Message a
// notification's messages hold to the notifiable's route.
pub fn channel() notification.Channel {
	return notification.channel[Notifiable, Route, Message]('slack', fn (n Notifiable) Route {
		return n.slack_route()
	}, fn (ctx context.Context, route Route, message Message) ! {
		mut bot := from(ctx, 'slack.channel')
		bot.post(ctx, route, message)!
	})
}

// post checks a message and posts it to a route, or records it on the
// fake.
fn (mut b Bot) post(ctx context.Context, route Route, message Message) ! {
	message.validate()!
	if route.webhook != '' && route.channel != '' {
		return error('slack: the route has a channel and a webhook: give it one')
	}
	if route.webhook == '' && route.channel == '' {
		return error('slack: the route has no channel or webhook: set channel or webhook')
	}
	if b.recording(Post{
		route:   route
		message: message
	})
	{
		return
	}
	if route.webhook != '' {
		post_webhook(ctx, route.webhook, message)!
	} else {
		post_message(ctx, route, message)!
	}
	b.logger.debug(ctx, 'Slack message posted', log.attr('route', route.str()))
}

fn slack_config(ctx context.Context) config.Slack {
	app := foundation.app_from(ctx) or { return config.Slack{} }
	return app.config.slack
}

fn client(cfg config.Slack) httpclient.Client {
	return httpclient.timeout(if cfg.timeout > 0 { cfg.timeout } else { 10 * time.second })
}

fn post_message(ctx context.Context, route Route, message Message) ! {
	cfg := slack_config(ctx)
	token := if route.token != '' { route.token } else { cfg.bot_token }
	if token == '' {
		return error('slack: the route has no bot token: set SLACK_BOT_TOKEN or give the route a token')
	}
	body := message.json(WireOptions{ channel: route.channel })!
	res := client(cfg).token(token).body(body.bytes(), 'application/json; charset=utf-8').post(ctx,
		'https://slack.com/api/chat.postMessage') or {
		return error("slack: couldn't send the message to Slack: ${err.msg()}")
	}
	if !res.successful() {
		return RejectedError{
			status:  res.status
			message: 'slack: Slack refused the message with HTTP ${res.status}'
		}
	}
	answer := jinja.from_json(res.body.bytestr()) or {
		return error("slack: Slack's answer doesn't decode: ${err.msg()}")
	}
	if !bool_of(item(answer, 'ok')) {
		code := text_of(item(answer, 'error'))
		return RejectedError{
			status:  res.status
			code:    code
			message: 'slack: Slack refused the message: ${code}'
		}
	}
}

fn post_webhook(ctx context.Context, url string, message Message) ! {
	body := message.json(WireOptions{})!
	res := client(slack_config(ctx)).body(body.bytes(), 'application/json; charset=utf-8').post(ctx,
		url) or {
		return error("slack: couldn't send the message to Slack's webhook: no response arrived")
	}
	if !res.successful() {
		return RejectedError{
			status:  res.status
			message: "slack: Slack's webhook refused the message with HTTP ${res.status}: ${res.text()}"
		}
	}
}

// RejectedError is Slack's refusal of a message or an installation.
pub struct RejectedError {
	Error
pub:
	// status is the HTTP status Slack answered with.
	status int
	// code is the error Slack's API named, such as channel_not_found.
	code    string
	message string
}

pub fn (e RejectedError) msg() string {
	return e.message
}

// permanent tells whether sending again can't succeed: an error code other
// than a rate limit or Slack's own trouble, or a client error status other
// than 408 and 429.
pub fn (e RejectedError) permanent() bool {
	if e.code != '' {
		return e.code !in ['ratelimited', 'rate_limited', 'internal_error', 'fatal_error',
			'service_unavailable', 'request_timeout']
	}
	return httpclient.permanent_status(e.status)
}
