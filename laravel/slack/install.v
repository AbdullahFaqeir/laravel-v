module slack

import context
import laravel.httpclient
import laravel.jinja

// Installation is what Slack gives when a workspace installs the app.
pub struct Installation {
pub:
	// bot_token posts as the app in the workspace: give it to the routes of
	// the workspace's notifications.
	bot_token   string
	bot_user_id string
	team_id     string
	team_name   string
	scopes      []string
	// webhook is the incoming webhook the installer chose, with the
	// incoming-webhook scope.
	webhook Webhook
}

// Webhook is an incoming webhook: its channel and URL.
pub struct Webhook {
pub:
	channel_id string
	channel    string
	url        string
}

// authorize_url is the address of Slack's consent screen, which installs
// the app with the bot scopes asked for and sends the person back to the
// app's Redirect URL with a code and state. Check state when they return.
// It panics without SLACK_CLIENT_ID.
pub fn authorize_url(ctx context.Context, state string, scopes ...string) string {
	cfg := slack_config(ctx)
	if cfg.client_id == '' {
		panic("slack.authorize_url needs your Slack app's client ID: set SLACK_CLIENT_ID")
	}
	query := httpclient.values({
		'client_id': cfg.client_id
		'scope':     scopes.join(',')
		'state':     state
	})
	return 'https://slack.com/oauth/v2/authorize?' + query.encode()
}

// install trades the code Slack sent back for the workspace's bot token.
pub fn install(ctx context.Context, code string) !Installation {
	cfg := slack_config(ctx)
	if cfg.client_id == '' || cfg.client_secret == '' {
		return error("slack: install needs your Slack app's credentials: set SLACK_CLIENT_ID and SLACK_CLIENT_SECRET")
	}
	form := httpclient.values({
		'code':          code
		'client_id':     cfg.client_id
		'client_secret': cfg.client_secret
	})
	res := client(cfg).form(form).post(ctx, 'https://slack.com/api/oauth.v2.access') or {
		return error("slack: couldn't reach Slack to install the app: ${err.msg()}")
	}
	if !res.successful() {
		return RejectedError{
			status:  res.status
			message: 'slack: Slack refused the installation with HTTP ${res.status}'
		}
	}
	answer := jinja.from_json(res.body.bytestr()) or {
		return error("slack: Slack's answer doesn't decode: ${err.msg()}")
	}
	if !bool_of(item(answer, 'ok')) {
		code_name := text_of(item(answer, 'error'))
		return RejectedError{
			status:  res.status
			code:    code_name
			message: 'slack: Slack refused the installation: ${code_name}'
		}
	}
	team := item(answer, 'team')
	hook := item(answer, 'incoming_webhook')
	scope := text_of(item(answer, 'scope'))
	return Installation{
		bot_token:   text_of(item(answer, 'access_token'))
		bot_user_id: text_of(item(answer, 'bot_user_id'))
		team_id:     text_of(item(team, 'id'))
		team_name:   text_of(item(team, 'name'))
		scopes:      if scope != '' { scope.split(',') } else { []string{} }
		webhook:     Webhook{
			channel_id: text_of(item(hook, 'channel_id'))
			channel:    text_of(item(hook, 'channel'))
			url:        text_of(item(hook, 'url'))
		}
	}
}
