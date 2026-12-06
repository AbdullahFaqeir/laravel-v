module config

import time

// Slack holds the credentials of the application's Slack app, which posts
// notifications, checks the interactions Slack sends, and installs itself
// in workspaces with Slack's OAuth flow.
pub struct Slack {
pub mut:
	// bot_token posts to channel routes that have no token of their own,
	// from SLACK_BOT_TOKEN, or SLACK_BOT_USER_OAUTH_TOKEN when
	// SLACK_BOT_TOKEN is unset.
	bot_token string
	// signing_secret checks the signatures of the interactions Slack
	// sends, from SLACK_SIGNING_SECRET.
	signing_secret string
	// client_id names the app in Slack's OAuth flow, from SLACK_CLIENT_ID.
	client_id string
	// client_secret proves the app in Slack's OAuth flow, from
	// SLACK_CLIENT_SECRET.
	client_secret string
	// timeout limits one request to Slack; zero is 10 seconds.
	timeout time.Duration
}

fn slack_from_env(env &Env) Slack {
	token := env.string('SLACK_BOT_TOKEN', '')
	user_token := env.string('SLACK_BOT_USER_OAUTH_TOKEN', '')
	return Slack{
		bot_token:      if token != '' { token } else { user_token }
		signing_secret: env.string('SLACK_SIGNING_SECRET', '')
		client_id:      env.string('SLACK_CLIENT_ID', '')
		client_secret:  env.string('SLACK_CLIENT_SECRET', '')
	}
}
