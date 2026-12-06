module slack

import net.urllib
import laravel.jinja

// Message is a Slack message: its text, which is mrkdwn and what
// notifications and screen readers show, and its Block Kit blocks.
pub struct Message {
pub:
	text   string
	blocks []Block
	// thread is the ts of the message to reply to in its thread.
	thread string
	// reply_broadcast shows a thread reply in the channel too.
	reply_broadcast bool
	// username and the icons replace the bot's name and picture, where the
	// app may.
	username            string
	icon_emoji          string
	icon_url            string
	hide_link_previews  bool
	hide_media_previews bool
}

// WireOptions are the fields a response to an interaction adds.
struct WireOptions {
	channel          string
	response_type    string
	replace_original ?bool
}

// wire is the message's JSON, in the Go port's field order.
fn (m Message) wire(opts WireOptions) !jinja.Value {
	mut w := jinja.new_value_map()
	if opts.channel != '' {
		w.insert(s('channel'), s(opts.channel))
	}
	if opts.response_type != '' {
		w.insert(s('response_type'), s(opts.response_type))
	}
	if replace := opts.replace_original {
		w.insert(s('replace_original'), jinja.from_bool(replace))
	}
	w.insert(s('text'), s(m.text))
	if m.blocks.len > 0 {
		mut blocks := []jinja.Value{}
		for block in m.blocks {
			blocks << block_wire(block)!
		}
		w.insert(s('blocks'), jinja.from_seq(blocks))
	}
	for key, value in {
		'thread_ts': m.thread
	} {
		if value != '' {
			w.insert(s(key), s(value))
		}
	}
	if m.reply_broadcast {
		w.insert(s('reply_broadcast'), jinja.from_bool(true))
	}
	for key, value in {
		'username':   m.username
		'icon_emoji': m.icon_emoji
		'icon_url':   m.icon_url
	} {
		if value != '' {
			w.insert(s(key), s(value))
		}
	}
	if m.hide_link_previews {
		w.insert(s('unfurl_links'), jinja.from_bool(false))
	}
	if m.hide_media_previews {
		w.insert(s('unfurl_media'), jinja.from_bool(false))
	}
	return jinja.from_map(w)
}

fn (m Message) json(opts WireOptions) !string {
	return jinja.marshal(m.wire(opts)!, jinja.MarshalOptions{})
}

// json_value is the message as Slack takes it, which a queued
// notification keeps.
pub fn (m Message) json_value() jinja.Value {
	return m.wire(WireOptions{}) or { jinja.none_value }
}

// from_json_text reads a message back from the JSON json_value wrote; its
// blocks come back as RawBlocks, written as they were.
pub fn (m Message) from_json_text(text string) !Message {
	v := jinja.from_json(text)!
	if v.kind() != .map {
		return error('a Slack message is a JSON object')
	}
	mut blocks := []Block{}
	for raw in items(item(v, 'blocks')) {
		blocks << RawBlock{
			json: jinja.marshal(raw, jinja.MarshalOptions{})!
		}
	}
	return Message{
		text:                text_of(item(v, 'text'))
		blocks:              blocks
		thread:              text_of(item(v, 'thread_ts'))
		reply_broadcast:     bool_of(item(v, 'reply_broadcast'))
		username:            text_of(item(v, 'username'))
		icon_emoji:          text_of(item(v, 'icon_emoji'))
		icon_url:            text_of(item(v, 'icon_url'))
		hide_link_previews:  is_false(item(v, 'unfurl_links'))
		hide_media_previews: is_false(item(v, 'unfurl_media'))
	}
}

// builder_url links to Slack's Block Kit Builder showing the message's
// blocks, to see how they look.
pub fn (m Message) builder_url() !string {
	w := m.wire(WireOptions{})!
	blocks := item(w, 'blocks')
	preview := obj([[s('blocks'), if blocks.kind() == .seq {
		blocks
	} else {
		jinja.from_seq([]jinja.Value{})
	}]])
	text := jinja.marshal(preview, jinja.MarshalOptions{})!
	return 'https://app.slack.com/block-kit-builder#' + urllib.query_escape(text).replace('+', '%20')
}

fn item(v jinja.Value, key string) jinja.Value {
	if v.kind() != .map {
		return jinja.none_value
	}
	return v.get_item(s(key)) or { jinja.none_value }
}

fn items(v jinja.Value) []jinja.Value {
	if v.kind() != .seq {
		return []
	}
	mut out := []jinja.Value{}
	n := v.len() or { 0 }
	for i in 0 .. n {
		out << v.get_item(jinja.from_i64(i)) or { continue }
	}
	return out
}

fn text_of(v jinja.Value) string {
	return v.as_str() or { '' }
}

fn bool_of(v jinja.Value) bool {
	return v.kind() == .bool && v.is_true()
}

fn is_false(v jinja.Value) bool {
	return v.kind() == .bool && !v.is_true()
}
