module slack

import context
import crypto.hmac
import crypto.sha256
import encoding.hex
import json2
import laravel.crypt
import laravel.date
import laravel.httpclient
import laravel.jinja
import laravel.jsontext
import laravel.log
import laravel.queue as queues
import laravel.web

// Action is what a button or menu does when someone clicks it. Its fields
// travel in the element, as JSON, so keep them to IDs:
//
//	struct Refund {
//		invoice int
//	}
//
//	fn (a Refund) handle(ctx context.Context, interaction &slack.Interaction) ! {
//		...
//		interaction.update(ctx, slack.Message{text: 'Invoice #${a.invoice} refunded'})!
//	}
//
// List its type in laravel.Options.slack_actions with slack.register, and
// carry one in an element with slack.action. It runs on a queue worker.
// An action with job_options runs with those queue options.
pub interface Action {
	handle(ctx context.Context, interaction &Interaction) !
}

// Named is an action that names itself, in place of its type's name.
pub interface Named {
	action_name() string
}

// ActionRef is an action an element carries: its name and its fields as
// JSON.
pub struct ActionRef {
pub:
	name string
	json string
	err  string
}

// action carries an action in a button or menu.
pub fn action[T](a T) ActionRef {
	json := jsontext.encode(a) or {
		return ActionRef{
			name: action_name[T]()
			err:  err.msg()
		}
	}
	return ActionRef{
		name: action_name[T]()
		json: json
	}
}

fn action_name[T]() string {
	$if T is Named {
		sample := []T{len: 1}[0]
		return sample.action_name()
	}
	return typeof[T]().name
}

// ActionType is an action type the application's messages carry, made
// with register.
pub struct ActionType {
pub:
	name      string
	type_name string
mut:
	decode fn (data string) !Decoded = unsafe { nil }
}

// Decoded is an action read back from its JSON, with its queue options.
struct Decoded {
	action  Action
	options queues.Options
}

// register lists an action type for laravel.Options.slack_actions or a
// package's Registrar.slack_actions, so its clicks can run it.
pub fn register[T]() ActionType {
	return ActionType{
		name:      action_name[T]()
		type_name: typeof[T]().name
		decode:    fn [T](data string) !Decoded {
			a := json2.decode[T](data)!
			mut options := queues.Options{}
			$if T is queues.WithOptions {
				options = a.job_options()
			}
			return Decoded{
				action:  Action(a)
				options: options
			}
		}
	}
}

// Interaction is a click: who made it, where, and what they chose.
pub struct Interaction {
pub:
	user_id               string @[json: 'user_id']
	team_id               string @[json: 'team_id'; omitempty]
	channel_id            string @[json: 'channel_id']
	message_ts            string @[json: 'message_ts']
	selected_user         string @[json: 'selected_user'; omitempty]
	selected_conversation string @[json: 'selected_conversation'; omitempty]
mut:
	response_url string @[skip]
}

// reply answers the person who clicked, with a message only they see.
pub fn (i &Interaction) reply(ctx context.Context, message Message) ! {
	i.respond(ctx, .replied, message, 'ephemeral', false)!
}

// update replaces the message that holds the element.
pub fn (i &Interaction) update(ctx context.Context, message Message) ! {
	i.respond(ctx, .updated, message, '', true)!
}

// delete deletes the message that holds the element.
pub fn (i &Interaction) delete(ctx context.Context) ! {
	if i.record(ctx, .deleted, Message{}) {
		return
	}
	i.post(ctx, '{"delete_original":true}')!
}

fn (i &Interaction) respond(ctx context.Context, kind Response, message Message, response_type string, replace_original bool) ! {
	message.validate()!
	if i.record(ctx, kind, message) {
		return
	}
	body := message.json(WireOptions{
		response_type:    response_type
		replace_original: replace_original
	})!
	i.post(ctx, body)!
}

fn (i &Interaction) record(ctx context.Context, kind Response, message Message) bool {
	mut bot := from(ctx, 'slack.Interaction')
	return bot.recording(Post{
		route:    Route{
			channel: i.channel_id
		}
		message:  message
		response: kind
	})
}

fn (i &Interaction) post(ctx context.Context, body string) ! {
	if i.response_url == '' {
		return error('slack: the interaction has no response URL to reply to')
	}
	res := client(slack_config(ctx)).body(body.bytes(), 'application/json; charset=utf-8').post(ctx,
		i.response_url) or { return error("slack: couldn't send the reply to Slack: no response arrived") }
	if !res.successful() {
		return error('slack: Slack refused the reply with HTTP ${res.status}: ${res.text()}')
	}
}

// run runs a queued action: data is what interactions queued. Queue
// workers call it.
pub fn (b &Bot) run(ctx context.Context, name string, data string) ! {
	v := jinja.from_json(data) or {
		return queues.fail(error("slack: the queued action ${name} doesn't decode: ${err.msg()}"))
	}
	if v.kind() != .map {
		return queues.fail(error("slack: the queued action ${name} doesn't decode: it isn't a JSON object"))
	}
	action_json := jinja.marshal(item(v, 'action'), jinja.MarshalOptions{}) or {
		return queues.fail(err)
	}
	decoded := b.decode(name, action_json) or { return queues.fail(err) }
	stored := item(v, 'interaction')
	interaction := &Interaction{
		user_id:               text_of(item(stored, 'user_id'))
		team_id:               text_of(item(stored, 'team_id'))
		channel_id:            text_of(item(stored, 'channel_id'))
		message_ts:            text_of(item(stored, 'message_ts'))
		selected_user:         text_of(item(stored, 'selected_user'))
		selected_conversation: text_of(item(stored, 'selected_conversation'))
		response_url:          text_of(item(v, 'response_url'))
	}
	decoded.action.handle(ctx, interaction)!
}

fn (b &Bot) decode(name string, data string) !Decoded {
	t := b.actions[name] or {
		return error("slack: there's no action named ${name}: add slack.register[T]() to laravel.Options.slack_actions")
	}
	return t.decode(data) or {
		return error("slack: the action ${name} doesn't decode; did its fields change after the message was sent? ${err.msg()}")
	}
}

// interactions is the handler Slack sends its interactions to, when someone
// clicks a button or chooses from a menu. Give it a route whose body stays
// raw, outside the CSRF check, and set the app's Interactivity Request URL
// to it:
//
//	route.post('/slack/interactions', slack.interactions).raw_body()
//
// It checks Slack's signature with SLACK_SIGNING_SECRET, and queues the
// action the element carries, answering Slack at once.
pub fn interactions(mut r web.Request) web.Response {
	mut bot := from(r.ctx, 'slack.interactions')
	secret := slack_config(r.ctx).signing_secret
	if secret == '' {
		bot.logger.error(r.ctx, 'Slack interactions need a signing secret: set SLACK_SIGNING_SECRET')
		return web.text('Server Error').with_status(500)
	}
	if !verify(r.ctx, secret, r.header_value('X-Slack-Request-Timestamp'), r.header_value('X-Slack-Signature'),
		r.body) {
		return web.text("The request isn't signed by Slack.").with_status(401)
	}
	q, has := bot.interaction(r.ctx, r.body) or {
		return web.text('The Slack interaction payload is malformed.').with_status(400)
	}
	if has {
		push := bot.queue or {
			bot.logger.error(r.ctx, "the Slack action can't be queued", log.attr('action', q.action),
				log.attr('error', 'slack: interactions need Options.queue, which laravel.new sets'))
			return web.text('Server Error').with_status(500)
		}
		push(r.ctx, q) or {
			bot.logger.error(r.ctx, "the Slack action can't be queued", log.attr('action', q.action),
				log.attr('error', err.msg()))
			return web.text('Server Error').with_status(500)
		}
	}
	return web.text('').with_status(200)
}

// verify checks a request's signature, made with the signing secret within
// five minutes of now.
fn verify(ctx context.Context, secret string, timestamp string, signature string, body string) bool {
	seconds := parse_int(timestamp) or { return false }
	mut gap := date.now(ctx).unix() - seconds
	if gap < 0 {
		gap = -gap
	}
	if gap > 5 * 60 {
		return false
	}
	if !signature.starts_with('v0=') {
		return false
	}
	sent := hex.decode(signature['v0='.len..]) or { return false }
	expected := hmac.new(secret.bytes(), ('v0:' + timestamp + ':' + body).bytes(), sha256.sum,
		sha256.block_size)
	return hmac.equal(sent, expected)
}

// parse_int reads a decimal integer as Go's strconv.ParseInt does.
fn parse_int(s string) ?i64 {
	digits := if s.starts_with('-') || s.starts_with('+') { s[1..] } else { s }
	if digits == '' || digits.len > 19 || !digits.bytes().all(it.is_digit()) {
		return none
	}
	return s.i64()
}

// interaction reads an interaction's payload, and returns the action to
// queue, if it runs one of the application's.
fn (b &Bot) interaction(ctx context.Context, body string) !(QueuedAction, bool) {
	form := httpclient.parse_query(body)
	payload := form.get('payload')
	p := jinja.from_json(payload)!
	if p.kind() != .map {
		return error('the payload is not a JSON object')
	}
	actions := items(item(p, 'actions'))
	if text_of(item(p, 'type')) != 'block_actions' || actions.len == 0 {
		return QueuedAction{}, false
	}
	used := actions[0]
	used_id := text_of(item(used, 'action_id'))
	if !used_id.contains('#') {
		return QueuedAction{}, false
	}
	name := used_id.all_before('#')
	rest := used_id.all_after('#')
	if name !in b.actions {
		b.logger.warn(ctx, "a Slack interaction names an action that isn't registered", log.attr('action',
			name))
		return QueuedAction{}, false
	}
	mut value := text_of(item(used, 'value'))
	kind := text_of(item(used, 'type'))
	if kind in ['users_select', 'conversations_select'] {
		value = rest
	} else if kind in ['static_select', 'overflow'] {
		value = text_of(item(item(used, 'selected_option'), 'value'))
	}
	if value == '' {
		return QueuedAction{}, false
	}
	container := item(p, 'container')
	channel_id := text_of(item(container, 'channel_id'))
	message_ts := text_of(item(container, 'message_ts'))
	if channel_id == '' || message_ts == '' {
		return error("slack: the interaction doesn't name the message that holds the element")
	}
	decoded := b.decode(name, value) or {
		b.logger.warn(ctx, "a Slack interaction's action couldn't be decoded", log.attr('action',
			name), log.attr('error', err.msg()))
		return QueuedAction{}, false
	}
	mut team := text_of(item(item(p, 'user'), 'team_id'))
	team_id := text_of(item(item(p, 'team'), 'id'))
	if team_id != '' {
		team = team_id
	}
	interaction := Interaction{
		user_id:               text_of(item(item(p, 'user'), 'id'))
		team_id:               team
		channel_id:            channel_id
		message_ts:            message_ts
		selected_user:         text_of(item(used, 'selected_user'))
		selected_conversation: text_of(item(used, 'selected_conversation'))
	}
	mut stored := jinja.new_value_map()
	stored.insert(s('action'), jinja.from_json(value)!)
	stored.insert(s('interaction'), jsontext.value(interaction))
	response_url := text_of(item(p, 'response_url'))
	if response_url != '' {
		stored.insert(s('response_url'), s(response_url))
	}
	return QueuedAction{
		action:  name
		data:    jinja.marshal(jinja.from_map(stored), jinja.MarshalOptions{})!
		options: decoded.options
	}, true
}

// queue_action is the application's QueueFunc: it encrypts the action with
// APP_KEY and dispatches a RunSlackAction job for it.
pub fn queue_action(ctx context.Context, action QueuedAction) ! {
	sealed := crypt.encrypt_string(ctx, action.data)!
	queues.from(ctx).dispatch(ctx, RunSlackAction{
		action:  action.action
		payload: sealed
		options: action.options
	})!
}

// RunSlackAction is the job that runs a clicked action. It names the
// action in the clear and keeps the interaction, with its response URL,
// encrypted. It runs with the action's own queue options.
pub struct RunSlackAction {
pub:
	action  string
	payload string
	options queues.Options
}

pub fn (j RunSlackAction) job_name() string {
	return 'laravel.slack.action'
}

pub fn (j RunSlackAction) job_options() queues.Options {
	return j.options
}

pub fn (j RunSlackAction) handle(ctx context.Context) ! {
	data := crypt.decrypt_string(ctx, j.payload) or {
		if err.msg() in [crypt.error_invalid_payload, crypt.error_invalid_mac, crypt.error_decrypt] {
			return queues.fail(err)
		}
		return err
	}
	bot := from(ctx, 'laravel.slack.action')
	bot.run(ctx, j.action, data)!
}

// action_job defines RunSlackAction for the application's jobs.
pub fn action_job() queues.Definition {
	return queues.job[RunSlackAction]()
}

