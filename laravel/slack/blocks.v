module slack

import laravel.jinja

// Block is one of a message's Block Kit blocks.
pub type Block = Actions | Context | Divider | Header | Image | JSONBlock | RawBlock | Section

// Element is an element of an actions block, or a section's accessory.
pub type Element = Button | ConversationsSelect | Image | Overflow | Select | UsersSelect

// ContextElement is an element of a context block: an image or mrkdwn
// text.
pub type ContextElement = Image | Markdown

// Markdown is mrkdwn text in a context block.
pub struct Markdown {
pub:
	text string
}

// Header is a header block: plain text, up to 150 characters.
pub struct Header {
pub:
	text string
}

// Section is a section block: mrkdwn text, up to 10 fields shown in two
// columns, and an element beside them.
pub struct Section {
pub:
	text      string
	fields    []Field
	accessory ?Element
}

// Field is a section's field: a bold label above its value, both mrkdwn.
pub struct Field {
pub:
	label string
	value string
}

fn (f Field) markdown() string {
	return '*' + f.label + '*\n' + f.value
}

// Divider is a line between blocks.
pub struct Divider {}

// Image is an image block, or an image in a section or context block,
// which have no title.
pub struct Image {
pub:
	url      string
	alt_text string
	title    string
}

// Context is a context block: small images and mrkdwn text.
pub struct Context {
pub:
	elements []ContextElement
}

// Actions is an actions block: buttons and menus.
pub struct Actions {
pub:
	elements []Element
}

// JSONBlock is a block Slack has that this module doesn't, as JSON, such
// as a rich_text block:
//
//	slack.JSONBlock{json: '{"type": "rich_text", "elements": []}'}
//
// Its keys are written sorted, as the Go port writes a map.
pub struct JSONBlock {
pub:
	json string
}

// RawBlock is a block read back from a queued message, written as it was.
pub struct RawBlock {
pub:
	json string
}

// Style colors a button.
pub enum Style {
	default
	primary
	danger
}

// Button is a button that opens url or runs action.
pub struct Button {
pub:
	label   string
	url     string
	action  ?ActionRef
	style   Style
	confirm ?Confirm
}

// Select is a menu of options, each running its own action of one type.
pub struct Select {
pub:
	placeholder string
	options     []Option
}

// Overflow is a menu of up to five options behind a "more" button.
pub struct Overflow {
pub:
	options []Option
}

// Option is a menu's option: its label and the action it runs.
pub struct Option {
pub:
	label  string
	action ActionRef
}

// UsersSelect is a menu of the workspace's people; the action runs with the
// one chosen in Interaction.selected_user.
pub struct UsersSelect {
pub:
	placeholder string
	action      ActionRef
}

// ConversationsSelect is a menu of the workspace's channels and
// conversations; the action runs with the one chosen in
// Interaction.selected_conversation.
pub struct ConversationsSelect {
pub:
	placeholder string
	action      ActionRef
}

// Confirm asks before a button runs its action. Empty labels are Slack's:
// "Are you sure?", "Confirm" and "Cancel".
pub struct Confirm {
pub:
	title   string
	text    string
	confirm string
	deny    string
}

fn (c Confirm) labels() (string, string, string) {
	title := if c.title != '' { c.title } else { 'Are you sure?' }
	yes := if c.confirm != '' { c.confirm } else { 'Confirm' }
	no := if c.deny != '' { c.deny } else { 'Cancel' }
	return title, yes, no
}

// kind names a block for its problems.
fn kind_of(block Block) string {
	return match block {
		Header { 'header' }
		Section { 'section' }
		Divider { 'divider' }
		Image { 'image' }
		Context { 'context' }
		Actions { 'actions' }
		JSONBlock, RawBlock { 'JSON' }
	}
}

fn obj(pairs [][]jinja.Value) jinja.Value {
	mut m := jinja.new_value_map()
	for pair in pairs {
		m.insert(pair[0], pair[1])
	}
	return jinja.from_map(m)
}

fn s(text string) jinja.Value {
	return jinja.from_str(text)
}

fn plain(text string) jinja.Value {
	return obj([[s('type'), s('plain_text')], [s('text'), s(text)]])
}

fn mrkdwn(text string) jinja.Value {
	return obj([[s('type'), s('mrkdwn')], [s('text'), s(text)]])
}

// block_wire is a block's JSON, in the Go port's field order.
fn block_wire(block Block) !jinja.Value {
	match block {
		Header {
			return obj([[s('type'), s('header')], [s('text'), plain(block.text)]])
		}
		Section {
			mut m := jinja.new_value_map()
			m.insert(s('type'), s('section'))
			if block.text != '' {
				m.insert(s('text'), mrkdwn(block.text))
			}
			if block.fields.len > 0 {
				m.insert(s('fields'), jinja.from_seq(block.fields.map(mrkdwn(it.markdown()))))
			}
			if accessory := block.accessory {
				m.insert(s('accessory'), element_wire(accessory))
			}
			return jinja.from_map(m)
		}
		Divider {
			return obj([[s('type'), s('divider')]])
		}
		Image {
			return image_wire(block)
		}
		Context {
			mut elements := []jinja.Value{}
			for e in block.elements {
				elements << match e {
					Image { image_wire(e) }
					Markdown { mrkdwn(e.text) }
				}
			}
			return obj([[s('type'), s('context')], [s('elements'), jinja.from_seq(elements)]])
		}
		Actions {
			return obj([[s('type'), s('actions')],
				[s('elements'), jinja.from_seq(block.elements.map(element_wire(it)))]])
		}
		JSONBlock {
			return sorted(jinja.from_json(block.json) or {
				return error("the JSON block isn't JSON: ${err.msg()}")
			})
		}
		RawBlock {
			return jinja.from_json(block.json)!
		}
	}
}

// sorted returns a JSON value with its objects' keys sorted, as Go writes
// a map.
fn sorted(v jinja.Value) jinja.Value {
	if v.kind() == .map {
		mut keys := []string{}
		iter := v.try_iter() or { return v }
		for key in iter {
			keys << key.as_str() or { continue }
		}
		keys.sort()
		mut m := jinja.new_value_map()
		for key in keys {
			m.insert(s(key), sorted(v.get_item(s(key)) or { jinja.none_value }))
		}
		return jinja.from_map(m)
	}
	if v.kind() == .seq {
		n := v.len() or { 0 }
		mut list := []jinja.Value{}
		for i in 0 .. n {
			list << sorted(v.get_item(jinja.from_i64(i)) or { jinja.none_value })
		}
		return jinja.from_seq(list)
	}
	return v
}

fn image_wire(i Image) jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(s('type'), s('image'))
	m.insert(s('image_url'), s(i.url))
	m.insert(s('alt_text'), s(i.alt_text))
	if i.title != '' {
		m.insert(s('title'), plain(i.title))
	}
	return jinja.from_map(m)
}

fn element_wire(element Element) jinja.Value {
	match element {
		Button {
			mut m := jinja.new_value_map()
			m.insert(s('type'), s('button'))
			m.insert(s('text'), plain(element.label))
			if element.url != '' {
				m.insert(s('url'), s(element.url))
			}
			if carried := element.action {
				m.insert(s('action_id'), s(action_id(carried.name, 'button', carried.json)))
				if carried.json != '' {
					m.insert(s('value'), s(carried.json))
				}
			}
			if element.style != .default {
				m.insert(s('style'), s(element.style.str()))
			}
			if confirm := element.confirm {
				title, yes, no := confirm.labels()
				m.insert(s('confirm'), obj([[s('title'), plain(title)],
					[s('text'), plain(confirm.text)], [s('confirm'), plain(yes)],
					[s('deny'), plain(no)]]))
			}
			return jinja.from_map(m)
		}
		Image {
			return image_wire(element)
		}
		Select {
			return choices('static_select', element.placeholder, element.options)
		}
		Overflow {
			return choices('overflow', '', element.options)
		}
		UsersSelect {
			return picker('users_select', element.placeholder, element.action)
		}
		ConversationsSelect {
			return picker('conversations_select', element.placeholder, element.action)
		}
	}
}

fn choices(kind string, placeholder string, options []Option) jinja.Value {
	mut name := ''
	mut values := []string{}
	mut list := []jinja.Value{}
	for o in options {
		if name == '' {
			name = o.action.name
		}
		values << o.action.json
		list << obj([[s('text'), plain(o.label)], [s('value'), s(o.action.json)]])
	}
	mut m := jinja.new_value_map()
	m.insert(s('type'), s(kind))
	m.insert(s('action_id'), s(action_id(name, kind, values.join('\n'))))
	m.insert(s('options'), jinja.from_seq(list))
	if placeholder != '' {
		m.insert(s('placeholder'), plain(placeholder))
	}
	return jinja.from_map(m)
}

fn picker(kind string, placeholder string, action ActionRef) jinja.Value {
	mut m := jinja.new_value_map()
	m.insert(s('type'), s(kind))
	m.insert(s('action_id'), s(action.name + '#' + action.json))
	if placeholder != '' {
		m.insert(s('placeholder'), plain(placeholder))
	}
	return jinja.from_map(m)
}

// action_id names an element's action and tells the elements of a block
// apart, as the Go port's: the action's name and an FNV-1a hash of the
// element's kind and what it carries.
fn action_id(name string, kind string, carried string) string {
	mut h := u32(2166136261)
	for c in kind.bytes() {
		h ^= u32(c)
		h *= 16777619
	}
	h ^= 0
	h *= 16777619
	for c in carried.bytes() {
		h ^= u32(c)
		h *= 16777619
	}
	return '${name}#${h:08x}'
}
