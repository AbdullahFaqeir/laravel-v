# Slack

- [Introduction](#introduction)
- [Configuration](#configuration)
- [Routing Slack Notifications](#routing-slack-notifications)
- [Formatting Messages](#formatting-messages)
    - [Blocks](#blocks)
    - [Text From People](#text-from-people)
- [Interactive Messages](#interactive-messages)
- [Installing Your App](#installing-your-app)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

`laravel.slack` posts Slack messages from [notifications](notifications.md):
Block Kit blocks, buttons and menus, checked against Slack's limits
before anything is sent, and actions that run when someone clicks.

<a name="configuration"></a>
## Configuration

| Variable | What it sets |
| --- | --- |
| `SLACK_BOT_TOKEN` | The bot token messages post with by default |
| `SLACK_SIGNING_SECRET` | The secret that signs Slack's interaction requests |
| `SLACK_CLIENT_ID`, `SLACK_CLIENT_SECRET` | The app's OAuth credentials, to install it in workspaces |

<a name="routing-slack-notifications"></a>
## Routing Slack Notifications

A notifiable with a `slack_route` method receives Slack messages: a
channel, posted with the route's bot token or `SLACK_BOT_TOKEN`, or an
incoming webhook:

```v
pub fn (t Team) slack_route() slack.Route {
	return slack.Route{
		channel: '#billing'
	}
}
```

<a name="formatting-messages"></a>
## Formatting Messages

```v
fn (n InvoicePaid) messages(_ Team) !notification.Messages {
	return notification.Messages{
		channels: [notification.Message(slack.Message{
			text: 'Invoice #${n.id} was paid by ${slack.escape(n.customer)}'
		})]
	}
}
```

<a name="blocks"></a>
### Blocks

```v
slack.Message{
	text:   'Invoice paid'
	blocks: [slack.Block(slack.Section{
		text:   'Paid *#${n.id}*.'
		fields: [slack.Field{'Amount', n.amount}]
	}), slack.Actions{
		elements: [slack.Element(slack.Button{
			label:  'Refund'
			action: slack.action(Refund{n.id})
			style:  .danger
		})]
	}]
}
```

Messages have header, section, divider, image, context and actions
blocks, buttons, menus, overflow menus and user and conversation pickers.
Every problem with a message is named before it is sent.

<a name="text-from-people"></a>
### Text From People

Text a person wrote goes through `slack.escape`. `slack.mention(id)`,
`slack.link(url, label)` and `slack.date(t)` write Slack's markup.

<a name="interactive-messages"></a>
## Interactive Messages

An element carries an action: a struct whose fields travel in the element
as JSON, and whose `handle` runs on a queue worker when someone clicks:

```v
struct Refund {
	invoice int
}

fn (r Refund) handle(ctx context.Context, interaction &slack.Interaction) ! {
	refund(ctx, r.invoice)!
	interaction.update(ctx, slack.Message{
		text: 'Refunded.'
	})!
}
```

List action types, and give Slack a route to call:

```v
laravel.Options{
	slack_actions: [slack.register[Refund]()]
}

// in routes: the handler checks Slack's signature within five minutes
route.post('/slack/interactions', slack.interactions).raw_body()
```

`interaction.reply`, `update` and `delete` answer a click.

<a name="installing-your-app"></a>
## Installing Your App

`slack.authorize_url(ctx, state, scopes...)` sends a workspace's admin to
Slack's consent screen, and `slack.install(ctx, code)` trades the code
for the workspace's bot token, which a route can carry.

<a name="testing"></a>
## Testing

```v
posts := slacktest.new(client.context())
```

records posts and the responses of actions.
