// Slack in an application: messages, routes, the fake, actions and their
// signed interactions, and installs, as the Go port's slack tests check
// them.
module laraveltest

import context
import crypto.hmac
import crypto.sha256
import net.urllib
import time
import laravel
import laravel.config
import laravel.date
import laravel.httpclienttest
import laravel.jinja
import laravel.jsontext
import laravel.notification
import laravel.notificationtest
import laravel.queue
import laravel.queuetest
import laravel.routing
import laravel.slack
import laravel.slacktest

fn test_text_from_users_is_escaped_and_markdown_is_not() {
	assert slack.escape('<!channel> & co') == '&lt;!channel&gt; &amp; co'
	assert '*${slack.escape('<!channel>')}* replied to ${slack.mention('U1')}' == '*&lt;!channel&gt;* replied to <@U1>'
	assert slack.link('https://x.test/a|b>c', '<b>') == '<https://x.test/a%7Cb%3Ec|&lt;b&gt;>'
	assert slack.mention('U1>') == '<@U1%3E>'
	assert slack.date(time.unix(1793376300)) == '<!date^1793376300^{date_short_pretty} at {time}|2026-10-30 16:05 UTC>'
}

// SlackTeam receives Slack messages at route.
struct SlackTeam {
	route slack.Route
}

fn (t SlackTeam) slack_route() slack.Route {
	return t.route
}

// Deployed posts message.
struct Deployed {
	message slack.Message
}

fn (d Deployed) messages(_ SlackTeam) !notification.Messages {
	return notification.Messages{
		channels: [notification.Message(d.message)]
	}
}

fn slack_app() &Client {
	return new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.slack.bot_token = 'xoxb-app'
		}
	})
}

fn slack_accepts() httpclienttest.Response {
	return httpclienttest.json({
		'ok': true
	})
}

// normalized writes JSON with its objects' keys sorted, to compare JSON as
// Go compares decoded maps.
fn normalized(text string) string {
	v := jinja.from_json(text) or { return 'invalid JSON: ${text}' }
	return jinja.marshal(sorted_keys(v), jinja.MarshalOptions{}) or { '' }
}

fn sorted_keys(v jinja.Value) jinja.Value {
	if v.kind() == .map {
		mut keys := []string{}
		iter := v.try_iter() or { return v }
		for key in iter {
			keys << key.as_str() or { continue }
		}
		keys.sort()
		mut m := jinja.new_value_map()
		for key in keys {
			m.insert(jinja.from_str(key), sorted_keys(v.get_item(jinja.from_str(key)) or {
				jinja.none_value
			}))
		}
		return jinja.from_map(m)
	}
	if v.kind() == .seq {
		n := v.len() or { 0 }
		mut list := []jinja.Value{}
		for i in 0 .. n {
			list << sorted_keys(v.get_item(jinja.from_i64(i)) or { jinja.none_value })
		}
		return jinja.from_seq(list)
	}
	return v
}

fn json_item(v jinja.Value, key string) jinja.Value {
	return v.get_item(jinja.from_str(key)) or { jinja.none_value }
}

fn json_at(v jinja.Value, i int) jinja.Value {
	return v.get_item(jinja.from_i64(i)) or { jinja.none_value }
}

fn test_notifications_post_block_kit_messages_with_the_routes_token() {
	client := slack_app()
	mut api := httpclienttest.new(client.context())
	api.respond('slack.com/api/*', slack_accepts())
	message := slack.Message{
		text:               'Invoice #42 was paid by ${slack.escape('<Taylor>')}'
		blocks:             [
			slack.Block(slack.Header{
				text: 'Invoice paid'
			}),
			slack.Section{
				text:      'Taylor paid invoice *#42*.'
				fields:    [slack.Field{
					label: 'Amount'
					value: r'$1,200'
				}]
				accessory: slack.Element(slack.Image{
					url:      'https://example.com/taylor.png'
					alt_text: 'Taylor'
				})
			},
			slack.Divider{},
			slack.Image{
				url:      'https://example.com/chart.png'
				alt_text: 'Revenue'
				title:    'This month'
			},
			slack.Context{
				elements: [
					slack.ContextElement(slack.Image{
						url:      'https://example.com/logo.png'
						alt_text: 'Example'
					}),
					slack.Markdown{'Sent by Example'},
				]
			},
			slack.Actions{
				elements: [
					slack.Element(slack.Button{
						label:   'View invoice'
						url:     'https://example.com/invoices/42'
						style:   .primary
						confirm: slack.Confirm{
							text: 'Leave Slack?'
						}
					}),
				]
			},
			slack.JSONBlock{
				json: '{"type": "rich_text", "elements": []}'
			},
		]
		thread:             '1700000000.000100'
		hide_link_previews: true
	}

	notification.send(client.context(), Deployed{message}, [
		SlackTeam{slack.Route{
			channel: 'C0123'
			token:   'xoxb-installed'
		}},
	])!

	sent := api.sent()
	assert sent.len == 1 && sent[0].url == 'https://slack.com/api/chat.postMessage'
		&& sent[0].has_header('Authorization', 'Bearer xoxb-installed')
	want := r'{"channel":"C0123","text":"Invoice #42 was paid by &lt;Taylor&gt;","thread_ts":"1700000000.000100","unfurl_links":false,"blocks":[{"type":"header","text":{"type":"plain_text","text":"Invoice paid"}},{"type":"section","text":{"type":"mrkdwn","text":"Taylor paid invoice *#42*."},"fields":[{"type":"mrkdwn","text":"*Amount*\n$1,200"}],"accessory":{"type":"image","image_url":"https://example.com/taylor.png","alt_text":"Taylor"}},{"type":"divider"},{"type":"image","image_url":"https://example.com/chart.png","alt_text":"Revenue","title":{"type":"plain_text","text":"This month"}},{"type":"context","elements":[{"type":"image","image_url":"https://example.com/logo.png","alt_text":"Example"},{"type":"mrkdwn","text":"Sent by Example"}]},{"type":"actions","elements":[{"type":"button","text":{"type":"plain_text","text":"View invoice"},"url":"https://example.com/invoices/42","style":"primary","confirm":{"title":{"type":"plain_text","text":"Are you sure?"},"text":{"type":"plain_text","text":"Leave Slack?"},"confirm":{"type":"plain_text","text":"Confirm"},"deny":{"type":"plain_text","text":"Cancel"}}}]},{"type":"rich_text","elements":[]}]}'
	assert normalized(sent[0].body.bytestr()) == normalized(want), sent[0].body.bytestr()
	// The body is in the Go port's field order.
	assert sent[0].body.bytestr().starts_with('{"channel":"C0123","text":')
}

fn test_routes_without_a_token_use_the_bot_token_and_webhooks_use_none() {
	client := slack_app()
	mut api := httpclienttest.new(client.context())
	api.respond('slack.com/api/*', slack_accepts())

	for route in [slack.Route{
		channel: '#ops'
	}, slack.Route{
		webhook: 'https://hooks.slack.com/services/T0/B0/X'
	}] {
		notification.send(client.context(), Deployed{slack.Message{
			text: 'Hi'
		}}, [SlackTeam{route}])!
	}

	sent := api.sent()
	assert sent.len == 2
	assert sent[0].has_header('Authorization', 'Bearer xoxb-app')
	assert sent[1].url == 'https://hooks.slack.com/services/T0/B0/X'
		&& sent[1].header.get('Authorization') == '' && sent[1].body.bytestr() == '{"text":"Hi"}'
}

fn test_messages_over_slacks_limits_fail_before_any_is_sent() {
	client := slack_app()
	api := httpclienttest.new(client.context())
	blocks := [slack.Block(slack.Header{
		text: 'x'.repeat(151)
	}), slack.Section{
		text: 'x'.repeat(3214)
	}]

	notification.send(client.context(), Deployed{slack.Message{
		text:   'Hi'
		blocks: blocks
	}}, [SlackTeam{slack.Route{
		channel: 'C1'
	}}]) or {
		assert err.msg().contains('block 1 (header): text has 151 characters; Slack allows 150; block 2 (section): text has 3,214 characters; Slack allows 3,000'), err.msg()
	}
	api.assert_nothing_sent()

	mut too_many := []slack.Block{}
	for _ in 0 .. 51 {
		too_many << slack.Divider{}
	}
	checks := {
		'the message: has no text':                                slack.Message{}
		'the message: has 51 blocks; Slack allows 50':             slack.Message{
			text:   'Hi'
			blocks: too_many
		}
		'block 1 (section): needs text or fields':                 slack.Message{
			text:   'Hi'
			blocks: [slack.Block(slack.Section{})]
		}
		'block 1 (actions): has 0 elements; Slack allows 1 to 25': slack.Message{
			text:   'Hi'
			blocks: [slack.Block(slack.Actions{})]
		}
		'block 1 (actions): has an image':                         slack.Message{
			text:   'Hi'
			blocks: [
				slack.Block(slack.Actions{
					elements: [slack.Element(slack.Image{
						url: 'u'
					})]
				}),
			]
		}
		'block 1 (context): has an image with a title':            slack.Message{
			text:   'Hi'
			blocks: [
				slack.Block(slack.Context{
					elements: [slack.ContextElement(slack.Image{
						url:   'u'
						title: 'T'
					})]
				}),
			]
		}
		'block 1 (actions): a button\'s label has 76 characters':  slack.Message{
			text:   'Hi'
			blocks: [
				slack.Block(slack.Actions{
					elements: [slack.Element(slack.Button{
						label: 'x'.repeat(76)
						url:   'u'
					})]
				}),
			]
		}
	}
	for want, message in checks {
		message.validate() or {
			assert err.msg().contains(want), err.msg()
			continue
		}
		assert false, 'validate passed, want an error that says ${want}'
	}
}

fn test_only_lasting_refusals_are_permanent() {
	refusal := fn (code string) httpclienttest.Response {
		return httpclienttest.json({
			'ok':    jsontext.value(false)
			'error': jsontext.value(code)
		})
	}
	channel := slack.Route{
		channel: 'C1'
	}
	webhook := slack.Route{
		webhook: 'https://hooks.slack.com/services/T0/B0/X'
	}
	cases := [
		SlackRefusal{channel, refusal('channel_not_found'), true},
		SlackRefusal{channel, refusal('invalid_auth'), true},
		SlackRefusal{channel, refusal('ratelimited'), false},
		SlackRefusal{channel, refusal('internal_error'), false},
		SlackRefusal{channel, httpclienttest.status(429), false},
		SlackRefusal{channel, httpclienttest.status(503), false},
		SlackRefusal{webhook, httpclienttest.status(404), true},
		SlackRefusal{webhook, httpclienttest.status(500), false},
	]
	for c in cases {
		client := slack_app()
		mut api := httpclienttest.new(client.context())
		api.respond('slack.com/*', c.answer)

		notification.send(client.context(), Deployed{slack.Message{
			text: 'Hi'
		}}, [SlackTeam{c.route}]) or {
			cause := if err is notification.ChannelError { err.cause } else { err }
			assert cause is slack.RejectedError, '${c.route}: ${err}'
			if cause is slack.RejectedError {
				assert cause.permanent() == c.permanent, '${c.route}: ${cause.msg()} is permanent ${cause.permanent()}'
			}
			continue
		}
		assert false, '${c.route}: the send succeeded'
	}
}

struct SlackRefusal {
	route     slack.Route
	answer    httpclienttest.Response
	permanent bool
}

fn test_failures_never_show_the_webhooks_url() {
	secret := 'https://hooks.slack.com/services/T0/B0/SECRET'
	for answer in [httpclienttest.Answer(httpclienttest.failed_connection()),
		httpclienttest.Answer(httpclienttest.status(500))] {
		client := slack_app()
		mut api := httpclienttest.new(client.context())
		api.respond('hooks.slack.com/*', answer)

		notification.send(client.context(), Deployed{slack.Message{
			text: 'Hi'
		}}, [SlackTeam{slack.Route{
			webhook: secret
		}}]) or {
			assert !err.msg().contains('SECRET'), err.msg()
			continue
		}
		assert false, 'the send succeeded'
	}
	got := '${slack.Route{
		webhook: secret
	}} ${slack.Route{
		channel: 'C1'
		token:   'xoxb-secret'
	}}'
	assert !got.contains('SECRET') && !got.contains('xoxb'), got
}

fn test_a_queued_message_posts_the_same_json_as_a_sent_one() {
	client := slack_app()
	mut api := httpclienttest.new(client.context())
	api.respond('slack.com/api/*', slack_accepts())
	message := slack.Message{
		text:                'Deployed'
		blocks:              [
			slack.Block(slack.Section{
				text:   'Deployed *forge*.'
				fields: [slack.Field{
					label: 'Commit'
					value: '`abc`'
				}]
			}),
		]
		reply_broadcast:     true
		hide_media_previews: true
	}
	to := [SlackTeam{slack.Route{
		channel: 'C1'
	}}]

	notification.send(client.context(), Deployed{message}, to)!
	notification.queue(client.context(), Deployed{message}, to)!

	sent := api.sent()
	assert sent.len == 2 && sent[0].body == sent[1].body, 'the sent and queued messages posted:\n${sent[0].body.bytestr()}\n${sent[1].body.bytestr()}'
	decoded := slack.Message{}.from_json_text(sent[0].body.bytestr())!
	assert decoded.reply_broadcast && decoded.hide_media_previews && !decoded.hide_link_previews
}

fn test_the_fakes_record_slack_messages() {
	ops := SlackTeam{slack.Route{
		channel: 'C0123'
	}}

	mut client := slack_app()
	posts := slacktest.new(client.context())
	notification.send(client.context(), Deployed{slack.Message{
		text: 'forge was deployed'
	}}, [ops, SlackTeam{}])!
	posts.assert_sent_times(1)
	posts.assert_sent(fn (post slack.Post) bool {
		return post.route.channel == 'C0123' && post.message.text == 'forge was deployed'
	})
	if _ := notification.send(client.context(), Deployed{slack.Message{}}, [ops]) {
		assert false, 'the fake posted a message without text, want the send to fail as a real one would'
	}
	both := SlackTeam{slack.Route{
		channel: 'C0123'
		webhook: 'https://hooks.slack.com/services/T0/B0/XXXX'
	}}
	notification.send(client.context(), Deployed{slack.Message{
		text: 'forge was deployed'
	}}, [both]) or { assert err.msg().contains('a channel and a webhook'), err.msg() }
	token_only := SlackTeam{slack.Route{
		token: 'xoxb-installed'
	}}
	notification.send(client.context(), Deployed{slack.Message{
		text: 'forge was deployed'
	}}, [token_only]) or { assert err.msg().contains('no channel or webhook'), err.msg() }
	posts.assert_sent_times(1)

	client = slack_app()
	notifications := notificationtest.new(client.context())
	notification.send(client.context(), Deployed{slack.Message{
		text: 'forge was deployed'
	}}, [ops])!
	notifications.assert_sent_to_matching[Deployed, SlackTeam](ops, fn (sent notificationtest.Sent[Deployed]) bool {
		message := sent.message[slack.Message]() or { return false }
		return message.text.contains('was deployed')
	})
}

fn test_post_message_encodes_channel_as_valid_json() {
	client := slack_app()
	mut api := httpclienttest.new(client.context())
	api.respond('slack.com/api/*', slack_accepts())

	notification.send(client.context(), Deployed{slack.Message{
		text: 'Hi'
	}}, [SlackTeam{slack.Route{
		channel: 'C\x01'
	}}])!

	body := jinja.from_json(api.sent()[0].body.bytestr())!
	assert (json_item(body, 'channel').as_str() or { '' }) == 'C\x01'
}

fn test_the_builder_url_previews_the_blocks() {
	link := slack.Message{
		text:   'Hi'
		blocks: [slack.Block(slack.Divider{})]
	}.builder_url()!
	assert link == 'https://app.slack.com/block-kit-builder#%7B%22blocks%22%3A%5B%7B%22type%22%3A%22divider%22%7D%5D%7D'
}

// Interactions.

const slack_secret = 'shh-secret'

struct SlackRefund {
	invoice int
}

fn (a SlackRefund) handle(ctx context.Context, interaction &slack.Interaction) ! {
	interaction.update(ctx, slack.Message{
		text: 'Invoice #${a.invoice} refunded by ${slack.mention(interaction.user_id)}'
	})!
}

struct SlackPriority {
	level int
}

fn (a SlackPriority) action_name() string {
	return 'tests.priority'
}

fn (a SlackPriority) handle(ctx context.Context, interaction &slack.Interaction) ! {
	interaction.reply(ctx, slack.Message{
		text: 'Priority ${a.level} for ${interaction.message_ts} in ${interaction.channel_id}'
	})!
}

struct SlackAssign {
	incident int
}

fn (a SlackAssign) handle(ctx context.Context, interaction &slack.Interaction) ! {
	interaction.reply(ctx, slack.Message{
		text: '#${a.incident} assigned to ${slack.mention(interaction.selected_user)}'
	})!
}

struct SlackEscalate {
	incident int
}

fn (a SlackEscalate) job_options() queue.Options {
	return queue.Options{
		queue:   'pager'
		tries:   5
		backoff: [time.minute]
	}
}

fn (a SlackEscalate) handle(_ context.Context, _ &slack.Interaction) ! {}

struct SlackNote {
	text string
}

fn (a SlackNote) handle(_ context.Context, _ &slack.Interaction) ! {}

fn slack_interaction_routes(mut route routing.Router, _ &config.Config) {
	route.post('/slack/interactions', slack.interactions).raw_body()
}

fn interactive() &Client {
	return new(laravel.Options{
		root:          '/nonexistent-laravel-root'
		configure:     fn (mut cfg config.Config, mut _ config.Env) {
			cfg.slack.bot_token = 'xoxb-app'
			cfg.slack.signing_secret = slack_secret
		}
		slack_actions: [slack.register[SlackRefund](), slack.register[SlackPriority](),
			slack.register[SlackAssign](), slack.register[SlackEscalate]()]
		routes:        laravel.Routes{
			api: slack_interaction_routes
		}
	})
}

// SignedInteraction is an interaction request: its body and headers.
struct SignedInteraction {
mut:
	body    string
	headers map[string]string
}

// signed is an interaction request with payload, signed with key age ago.
fn signed(c &Client, payload string, age time.Duration, key string) SignedInteraction {
	body := 'payload=' + urllib.query_escape(payload)
	timestamp := (date.now(c.context()).unix() - i64(age / time.second)).str()
	mac := hmac.new(key.bytes(), ('v0:' + timestamp + ':' + body).bytes(), sha256.sum,
		sha256.block_size)
	return SignedInteraction{
		body:    body
		headers: {
			'Content-Type':              'application/x-www-form-urlencoded'
			'X-Slack-Request-Timestamp': timestamp
			'X-Slack-Signature':         'v0=' + mac.hex()
		}
	}
}

fn (c &Client) interact(req SignedInteraction) TestResponse {
	return c.request('POST', '/api/slack/interactions', headers: req.headers, body: req.body)
}

// clicked is a block_actions payload for one element of a message, as Slack
// sends it, with the fields the click adds.
fn clicked(element jinja.Value, used map[string]jinja.Value) string {
	mut id := json_item(element, 'action_id')
	if id.kind() in [.none_, .undefined] {
		id = jinja.from_str('WaXA')
	}
	mut action := jinja.new_value_map()
	action.insert(jinja.from_str('type'), json_item(element, 'type'))
	action.insert(jinja.from_str('action_id'), id)
	action.insert(jinja.from_str('block_id'), jinja.from_str('b1'))
	for key, value in used {
		action.insert(jinja.from_str(key), value)
	}
	return clicked_payload(jinja.from_map(action), true)
}

fn clicked_payload(action jinja.Value, with_container bool) string {
	container := if with_container {
		',"container":{"type":"message","channel_id":"C0123","message_ts":"1.2"}'
	} else {
		''
	}
	return '{"type":"block_actions","user":{"id":"U777","team_id":"T1"},"team":{"id":"T1"}${container},"response_url":"https://hooks.slack.com/actions/T1/1/xyz","actions":[${jinja.marshal(action,
		jinja.MarshalOptions{}) or { '' }}]}'
}

fn button(action_id string) jinja.Value {
	return jinja.from_json('{"type":"button","action_id":${jsontext.encode(action_id) or { '' }}}') or {
		jinja.none_value
	}
}

fn test_buttons_and_menus_run_their_actions_with_the_interaction() {
	client := interactive()
	mut api := httpclienttest.new(client.context())
	api.respond('slack.com/api/*', slack_accepts())
	api.respond('hooks.slack.com/actions/*', slack_accepts())
	message := slack.Message{
		text:   'Taylor paid invoice #42'
		blocks: [
			slack.Block(slack.Actions{
				elements: [
					slack.Element(slack.Button{
						label: 'View'
						url:   'https://forge.test/invoices/42'
						style: .primary
					}),
					slack.Button{
						label:   'Refund'
						action:  slack.action(SlackRefund{42})
						style:   .danger
						confirm: slack.Confirm{
							text: r'Refund $1,200?'
						}
					},
					slack.Select{
						placeholder: 'Priority'
						options:     [
							slack.Option{
								label:  'Low'
								action: slack.action(SlackPriority{1})
							},
							slack.Option{
								label:  'High'
								action: slack.action(SlackPriority{2})
							},
						]
					},
					slack.UsersSelect{
						placeholder: 'Assign'
						action:      slack.action(SlackAssign{42})
					},
				]
			}),
		]
	}
	notification.send(client.context(), Deployed{message}, [SlackTeam{slack.Route{
		channel: 'C0123'
	}}])!
	posted := jinja.from_json(api.sent()[0].body.bytestr())!
	elements := json_item(json_at(json_item(posted, 'blocks'), 0), 'elements')
	assert (json_item(json_at(elements, 3), 'action_id').as_str() or { '' }) == 'laraveltest.SlackAssign#{"incident":42}'
	options := json_item(json_at(elements, 2), 'options')

	for i, used in [map[string]jinja.Value{}, {
		'value': json_item(json_at(elements, 1), 'value')
	}, {
		'selected_option': jinja.from_json('{"value":${jsontext.encode(json_item(json_at(options,
			1), 'value').as_str() or { '' }) or { '' }}}') or { jinja.none_value }
	}, {
		'selected_user': jinja.from_str('U999')
	}] {
		client.interact(signed(client, clicked(json_at(elements, i), used), 10 * time.second,
			slack_secret)).assert_ok()
	}
	mut outside := jinja.new_value_map()
	outside.insert(jinja.from_str('type'), jinja.from_str('button'))
	outside.insert(jinja.from_str('action_id'), json_item(json_at(elements, 1), 'action_id'))
	outside.insert(jinja.from_str('block_id'), jinja.from_str('b1'))
	outside.insert(jinja.from_str('value'), json_item(json_at(elements, 1), 'value'))
	client.interact(signed(client, clicked_payload(jinja.from_map(outside), false), 10 * time.second,
		slack_secret)).assert_status(400)

	mut replies := []string{}
	for req in api.sent()[1..] {
		assert req.url == 'https://hooks.slack.com/actions/T1/1/xyz', 'a reply went to ${req.url}, want the response URL'
		replies << normalized(req.body.bytestr())
	}
	assert replies == [
		normalized('{"text":"Invoice #42 refunded by <@U777>","replace_original":true}'),
		normalized('{"text":"Priority 2 for 1.2 in C0123","response_type":"ephemeral","replace_original":false}'),
		normalized('{"text":"#42 assigned to <@U999>","response_type":"ephemeral","replace_original":false}'),
	]
}

fn test_the_fake_records_an_actions_responses_in_place_of_posting_them() {
	client := interactive()
	api := httpclienttest.new(client.context())
	posts := slacktest.new(client.context())
	interaction := &slack.Interaction{
		user_id:    'U777'
		channel_id: 'C0123'
		message_ts: '1.2'
	}

	SlackRefund{42}.handle(client.context(), interaction)!
	SlackPriority{2}.handle(client.context(), interaction)!
	interaction.delete(client.context())!
	if _ := interaction.reply(client.context(), slack.Message{}) {
		assert false, 'the fake recorded a reply without text, want it to fail as a real reply would'
	}

	mut got := []string{}
	for post in posts.sent() {
		got << '${post.response} ${post.route.channel} ${post.message.text}'
	}
	assert got == [
		'update C0123 Invoice #42 refunded by <@U777>',
		'reply C0123 Priority 2 for 1.2 in C0123',
		'delete C0123 ',
	]
	posts.assert_sent(fn (post slack.Post) bool {
		return post.response == .updated
	})
	api.assert_nothing_sent()
}

fn test_a_packages_actions_run_when_clicked() {
	client := new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.slack.signing_secret = slack_secret
		}
		providers: [
			laravel.ServiceProvider{
				name:     'refunds'
				register: fn (mut app laravel.Registrar) {
					app.slack_actions(slack.register[SlackRefund]())
				}
			},
		]
		routes:    laravel.Routes{
			api: slack_interaction_routes
		}
	})
	mut api := httpclienttest.new(client.context())
	api.respond('hooks.slack.com/actions/*', slack_accepts())

	client.interact(signed(client, clicked(button('laraveltest.SlackRefund#0'), {
		'value': jinja.from_str('{"invoice":7}')
	}), 0, slack_secret)).assert_ok()

	api.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.data()['text'] == 'Invoice #7 refunded by <@U777>'
	})
}

fn test_interactions_slack_didnt_sign_just_now_are_refused() {
	client := interactive()
	mut api := httpclienttest.new(client.context())
	api.prevent_stray_requests()
	payload := clicked(button('laraveltest.SlackRefund#0'), {
		'value': jinja.from_str('{"invoice":1}')
	})

	mut forged := signed(client, payload, 0, slack_secret)
	forged.headers['X-Slack-Signature'] = 'v0=00'
	mut tampered := signed(client, payload, 0, slack_secret)
	tampered.body = ''
	mut unsigned := signed(client, payload, 0, slack_secret)
	unsigned.headers.delete('X-Slack-Signature')
	for req in [forged, tampered, unsigned, signed(client, payload, 6 * time.minute, slack_secret),
		signed(client, payload, 0, 'other')] {
		client.interact(req).assert_status(401)
	}
	api.assert_nothing_sent()
}

fn test_an_empty_signing_secret_lets_no_request_through() {
	client := new(laravel.Options{
		root:          '/nonexistent-laravel-root'
		slack_actions: [slack.register[SlackRefund]()]
		routes:        laravel.Routes{
			api: slack_interaction_routes
		}
	})
	payload := clicked(button('laraveltest.SlackRefund#0'), {
		'value': jinja.from_str('{"invoice":1}')
	})

	client.interact(signed(client, payload, 0, '')).assert_status(500)
}

fn test_unknown_or_undecodable_actions_are_answered_and_skipped() {
	client := interactive()
	mut api := httpclienttest.new(client.context())
	api.prevent_stray_requests()

	for payload in [
		clicked(button('app/actions.Gone#0'), {
			'value': jinja.from_str('{}')
		}),
		clicked(button('laraveltest.SlackRefund#0'), {
			'value': jinja.from_str('{"invoice":"forty-two"}')
		}),
	] {
		client.interact(signed(client, payload, 0, slack_secret)).assert_ok()
	}
	api.assert_nothing_sent()
}

fn test_actions_over_slacks_limits_are_told_to_carry_ids() {
	message := slack.Message{
		text:   'Notes'
		blocks: [
			slack.Block(slack.Actions{
				elements: [
					slack.Element(slack.Button{
						label:  'x'.repeat(76)
						action: slack.action(SlackRefund{})
					}),
					slack.Button{
						label:  'Save'
						action: slack.action(SlackNote{'x'.repeat(2000)})
					},
					slack.Select{
						placeholder: 'Mixed'
						options:     [
							slack.Option{
								label:  'A'
								action: slack.action(SlackRefund{})
							},
							slack.Option{
								label:  'B'
								action: slack.action(SlackAssign{})
							},
						]
					},
					slack.Overflow{},
				]
			}),
		]
	}

	message.validate() or {
		for want in ["a button's label has 76 characters; Slack allows 75; ",
			"a button's action has 2,011 characters; Slack allows 2,000, so keep an action's fields to IDs",
			"a menu's options run one type of action",
			"has 0 an overflow menu's options; Slack allows 1 to 5"] {
			assert err.msg().contains(want), 'validate returned ${err.msg()}, want an error that says ${want}'
		}
		return
	}
	assert false, 'the message passed'
}

fn test_pickers_omit_empty_placeholder() {
	client := slack_app()
	mut api := httpclienttest.new(client.context())
	api.respond('slack.com/api/*', slack_accepts())
	notification.send(client.context(), Deployed{slack.Message{
		text:   'Assign'
		blocks: [
			slack.Block(slack.Actions{
				elements: [slack.Element(slack.UsersSelect{
					action: slack.action(SlackAssign{7})
				}), slack.ConversationsSelect{
					action: slack.action(SlackEscalate{7})
				}]
			}),
		]
	}}, [SlackTeam{slack.Route{
		channel: 'C1'
	}}])!
	body := api.sent()[0].body.bytestr()
	assert !body.contains('placeholder'), body
}

fn test_elements_in_one_block_get_different_action_ids() {
	client := slack_app()
	mut api := httpclienttest.new(client.context())
	api.respond('slack.com/api/*', slack_accepts())
	notification.send(client.context(), Deployed{slack.Message{
		text:   'Refund'
		blocks: [
			slack.Block(slack.Actions{
				elements: [
					slack.Element(slack.Button{
						label:  'Refund'
						action: slack.action(SlackRefund{1})
					}),
					slack.Button{
						label:  'Refund twice'
						action: slack.action(SlackRefund{2})
					},
					slack.Overflow{
						options: [slack.Option{
							label:  'Refund'
							action: slack.action(SlackRefund{1})
						}]
					},
					slack.Select{
						placeholder: 'Refund'
						options:     [slack.Option{
							label:  'Refund'
							action: slack.action(SlackRefund{1})
						}]
					},
				]
			}),
		]
	}}, [SlackTeam{slack.Route{
		channel: 'C1'
	}}])!
	posted := jinja.from_json(api.sent()[0].body.bytestr())!
	elements := json_item(json_at(json_item(posted, 'blocks'), 0), 'elements')
	mut seen := map[string]bool{}
	for i in 0 .. 4 {
		seen[json_item(json_at(elements, i), 'action_id').as_str() or { '' }] = true
	}
	assert seen.len == 4, '${seen}'
}

struct SlackRenamed {}

fn (a SlackRenamed) action_name() string {
	return 'tests.priority'
}

fn (a SlackRenamed) handle(_ context.Context, _ &slack.Interaction) ! {}

fn test_two_action_types_with_one_name_stop_the_application() {
	laravel.new(laravel.Options{
		root:          '/nonexistent-laravel-root'
		testing:       true
		slack_actions: [slack.register[SlackPriority](), slack.register[SlackRenamed]()]
	}) or {
		assert err.msg().contains('are both named tests.priority'), err.msg()
		return
	}
	assert false, 'the application started'
}

fn test_a_queued_action_keeps_its_response_url_encrypted_and_a_worker_runs_it() {
	client := interactive()
	mut api := httpclienttest.new(client.context())
	api.respond('hooks.slack.com/actions/*', slack_accepts())
	jobs := queuetest.new(client.context(), queuetest.Options{})

	client.interact(signed(client, clicked(button('laraveltest.SlackRefund#0'), {
		'value': jinja.from_str('{"invoice":42}')
	}), 0, slack_secret)).assert_ok()

	pushed := jobs.pushed[slack.RunSlackAction]()
	assert pushed.len == 1, 'pushed ${pushed.len} jobs, want 1'
	stored := jsontext.encode(pushed[0].job)!
	assert !stored.contains('hooks.slack.com') && stored.contains('laraveltest.SlackRefund'), 'the job stores ${stored}, want the action\'s name without the response URL'
	api.assert_nothing_sent()

	queuetest.attempt(client.context(), pushed[0].job, 1).assert_succeeded()
	api.assert_sent(fn (req &httpclienttest.Request) bool {
		return req.data()['text'] == 'Invoice #42 refunded by <@U777>'
	})
}

fn test_a_queued_action_runs_with_its_own_job_options() {
	client := interactive()
	jobs := queuetest.new(client.context(), queuetest.Options{})

	client.interact(signed(client, clicked(button('laraveltest.SlackEscalate#0'), {
		'value': jinja.from_str('{"incident":7}')
	}), 0, slack_secret)).assert_ok()

	pushed := jobs.pushed[slack.RunSlackAction]()
	assert pushed.len == 1, 'pushed ${pushed.len} jobs, want 1'
	assert pushed[0].queue == 'pager', 'the action joined the ${pushed[0].queue} queue, want pager'
	options := pushed[0].job.job_options()
	assert options.queue == 'pager' && options.tries == 5 && options.backoff == [time.minute]
}

// Installs.

fn distributed() &Client {
	return new(laravel.Options{
		root:      '/nonexistent-laravel-root'
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			cfg.slack.client_id = '123.456'
			cfg.slack.client_secret = 'client-secret'
		}
	})
}

fn test_the_authorize_url_asks_for_the_bot_scopes_with_the_state() {
	client := distributed()

	got := urllib.parse(slack.authorize_url(client.context(), 's&t=1', 'chat:write', 'incoming-webhook'))!
	assert got.host == 'slack.com' && got.path == '/oauth/v2/authorize'
	query := got.query()
	assert query.get('client_id') or { '' } == '123.456'
	assert query.get('scope') or { '' } == 'chat:write,incoming-webhook'
	assert query.get('state') or { '' } == 's&t=1'
	assert query.len == 3
}

fn test_install_trades_the_code_for_the_workspaces_bot_token() {
	client := distributed()
	mut api := httpclienttest.new(client.context())
	api.respond('slack.com/api/oauth.v2.access', httpclienttest.json(jsontext.value(jinja.from_json('{"ok":true,"access_token":"xoxb-installed","scope":"chat:write,incoming-webhook","bot_user_id":"U0BOT","team":{"id":"T0123","name":"Acme"},"incoming_webhook":{"channel_id":"C0123","channel":"#deploys","url":"https://hooks.slack.com/services/T0/B0/X"}}') or {
		jinja.none_value
	})))

	installation := slack.install(client.context(), 'code-1')!

	assert installation == slack.Installation{
		bot_token:   'xoxb-installed'
		bot_user_id: 'U0BOT'
		team_id:     'T0123'
		team_name:   'Acme'
		scopes:      ['chat:write', 'incoming-webhook']
		webhook:     slack.Webhook{
			channel_id: 'C0123'
			channel:    '#deploys'
			url:        'https://hooks.slack.com/services/T0/B0/X'
		}
	}
	sent := api.sent()
	assert sent.len == 1 && sent[0].method == 'POST'
	assert sent[0].data() == {
		'code':          'code-1'
		'client_id':     '123.456'
		'client_secret': 'client-secret'
	}
}

fn test_install_reports_slacks_refusal() {
	for answer, code in {
		'refused': 'invalid_code'
		'down':    ''
	} {
		client := distributed()
		mut api := httpclienttest.new(client.context())
		if answer == 'refused' {
			api.respond('slack.com/*', httpclienttest.json({
				'ok':    jsontext.value(false)
				'error': jsontext.value('invalid_code')
			}))
		} else {
			api.respond('slack.com/*', httpclienttest.status(503))
		}

		slack.install(client.context(), 'used') or {
			assert err is slack.RejectedError, err.msg()
			if err is slack.RejectedError {
				assert err.code == code
			}
			continue
		}
		assert false, 'the install succeeded'
	}
}

fn test_install_needs_the_apps_credentials() {
	client := new(laravel.Options{
		root: '/nonexistent-laravel-root'
	})
	api := httpclienttest.new(client.context())

	if _ := slack.install(client.context(), 'code-1') {
		assert false, 'install succeeded without SLACK_CLIENT_ID and SLACK_CLIENT_SECRET'
	}
	api.assert_nothing_sent()
}
