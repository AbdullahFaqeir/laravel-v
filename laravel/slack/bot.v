module slack

import context
import sync
import laravel.log
import laravel.queue as queues

// Recorder records what the application posts to Slack in place of posting
// it, as slacktest's fake does.
pub interface Recorder {
mut:
	record(post Post)
}

// Post is a message the application posted, or a response to an
// interaction.
pub struct Post {
pub:
	route    Route
	message  Message
	response Response
}

// Response is how an action answered its interaction, or posted for a
// message a notification posted.
pub enum Response {
	posted
	replied
	updated
	deleted
}

pub fn (r Response) str() string {
	return match r {
		.posted { '' }
		.replied { 'reply' }
		.updated { 'update' }
		.deleted { 'delete' }
	}
}

@[params]
pub struct Options {
pub:
	// actions are the action types the application's messages carry, made
	// with slack.register.
	actions []ActionType
	// queue queues an interaction's action; laravel.new gives queue_action.
	queue  ?QueueFunc
	logger &log.Logger = unsafe { nil }
}

// Bot posts the application's messages and runs the actions people click.
@[heap]
pub struct Bot {
	logger &log.Logger = unsafe { nil }
	queue  ?QueueFunc
mut:
	actions  map[string]ActionType
	mu       &sync.Mutex = sync.new_mutex()
	recorder ?Recorder
}

// new builds the application's bot, and returns the problems its actions
// have, such as two types with one name.
pub fn new(opts Options) (&Bot, []string) {
	mut b := &Bot{
		logger: if isnil(opts.logger) { log.default_logger() } else { opts.logger }
		queue:  opts.queue
	}
	mut problems := []string{}
	for action in opts.actions {
		if other := b.actions[action.name] {
			if other.type_name != action.type_name {
				problems << 'slack: ${other.type_name} and ${action.type_name} are both named ${action.name}: give one an action_name method'
			}
			continue
		}
		b.actions[action.name] = action
	}
	return b, problems
}

// fake makes recorder take what the application posts, as slacktest.new
// does. It returns false, and changes nothing, when a fake is there
// already.
pub fn (mut b Bot) fake(recorder Recorder) bool {
	b.mu.lock()
	defer {
		b.mu.unlock()
	}
	if _ := b.recorder {
		return false
	}
	b.recorder = recorder
	return true
}

// recording records a post on the fake, and returns false without one.
fn (mut b Bot) recording(post Post) bool {
	b.mu.lock()
	mut recorder := b.recorder or {
		b.mu.unlock()
		return false
	}
	b.mu.unlock()
	recorder.record(post)
	return true
}

const bot_key = 'laravel.slack.bot'

// with_bot returns a copy of ctx that carries the application's bot.
// Laravel calls it when it builds the application.
pub fn with_bot(ctx context.Context, bot &Bot) context.Context {
	return context.with_value(ctx, bot_key, context.Any(bot))
}

// bot_of returns the bot of the application ctx carries.
pub fn bot_of(ctx context.Context) ?&Bot {
	if value := ctx.value(bot_key) {
		if value is &Bot {
			return value
		}
	}
	return none
}

fn from(ctx context.Context, function string) &Bot {
	return bot_of(ctx) or {
		panic(function +
			" needs the application's context, but ctx doesn't carry it: pass the request, the ctx that your command received, or client.context() in a test, not context.background()")
	}
}

// QueuedAction is an interaction's action on its way to the queue.
pub struct QueuedAction {
pub:
	action  string
	data    string
	options queues.Options
}

// QueueFunc queues an action. laravel.new gives queue_action.
pub type QueueFunc = fn (ctx context.Context, action QueuedAction) !
