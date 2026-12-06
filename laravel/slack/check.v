module slack

// validate checks the message against Slack's limits, so one Slack would
// refuse fails before anything is sent, with every problem it has.
pub fn (m Message) validate() ! {
	mut c := &Check{
		place: 'the message'
	}
	if m.text == '' {
		c.fail('has no text')
	}
	if m.blocks.len > 50 {
		c.fail('has ${m.blocks.len} blocks; Slack allows 50')
	}
	for i, block in m.blocks {
		c.block(i + 1, block)
	}
	if c.problems.len > 0 {
		return error("slack: the message can't be sent: " + c.problems.join('; '))
	}
}

@[heap]
struct Check {
mut:
	place    string
	problems []string
}

fn (mut c Check) block(number int, block Block) {
	c.place = 'block ${number} (${kind_of(block)})'
	match block {
		Header {
			c.length('text', block.text, 150)
		}
		Section {
			c.section(block)
		}
		Image {
			c.image(block)
		}
		Context {
			c.count('elements', block.elements.len, 1, 10)
			for element in block.elements {
				match element {
					Markdown { c.length('text', element.text, 3000) }
					Image { c.element_image(element) }
				}
			}
		}
		Actions {
			c.count('elements', block.elements.len, 1, 25)
			for element in block.elements {
				if element is Image {
					c.fail('has an image; images go in sections and context blocks')
					continue
				}
				c.element(element)
			}
		}
		else {}
	}
}

fn (mut c Check) section(s Section) {
	if s.text == '' && s.fields.len == 0 {
		c.fail('needs text or fields')
	}
	c.length('text', s.text, 3000)
	if s.fields.len > 10 {
		c.fail('has ${s.fields.len} fields; Slack allows 10')
	}
	for field in s.fields {
		c.length('a field', field.markdown(), 2000)
	}
	if accessory := s.accessory {
		c.element(accessory)
	}
}

fn (mut c Check) element(element Element) {
	match element {
		Button { c.button(element) }
		Image { c.element_image(element) }
		Select { c.choices('a menu', element.placeholder, element.options, 100) }
		Overflow { c.choices('an overflow menu', '', element.options, 5) }
		UsersSelect { c.picker(element.placeholder, element.action) }
		ConversationsSelect { c.picker(element.placeholder, element.action) }
	}
}

fn (mut c Check) choices(what string, placeholder string, options []Option, most int) {
	c.length("a menu's placeholder", placeholder, 150)
	c.count(what + "'s options", options.len, 1, most)
	mut name := ''
	for option in options {
		c.length("an option's label", option.label, 75)
		carried := option.action
		c.action("an option's action", carried, carried.json, 150)
		if name != '' && carried.name != '' && carried.name != name {
			c.fail("has options with the actions ${name} and ${carried.name}; a menu's options run one type of action")
		}
		if name == '' {
			name = carried.name
		}
	}
}

fn (mut c Check) picker(placeholder string, action ActionRef) {
	c.length("a menu's placeholder", placeholder, 150)
	c.action("a menu's action", action, action.name + '#' + action.json, 255)
}

fn (mut c Check) action(what string, action ActionRef, carried string, most int) {
	if action.err != '' {
		name := if action.name != '' { action.name } else { '(nil)' }
		c.fail("has an action ${name} that couldn't be encoded: ${action.err}")
		return
	}
	c.limit(what, carried, most, ", so keep an action's fields to IDs")
}

fn (mut c Check) button(b Button) {
	c.length("a button's label", b.label, 75)
	c.length("a button's URL", b.url, 3000)
	if carried := b.action {
		if b.url != '' {
			c.fail('has a button with a URL and an action; give it one')
		} else {
			c.action("a button's action", carried, carried.json, 2000)
		}
	}
	if confirm := b.confirm {
		title, yes, no := confirm.labels()
		c.length("a confirmation's title", title, 100)
		c.length("a confirmation's text", confirm.text, 300)
		c.length("a confirmation's button", yes, 30)
		c.length("a confirmation's button", no, 30)
	}
}

fn (mut c Check) image(i Image) {
	c.length('the image URL', i.url, 3000)
	c.length('the alternative text', i.alt_text, 2000)
	c.length('the title', i.title, 2000)
}

fn (mut c Check) element_image(i Image) {
	c.image(i)
	if i.title != '' {
		c.fail('has an image with a title; only image blocks have titles')
	}
}

fn (mut c Check) length(what string, text string, most int) {
	c.limit(what, text, most, '')
}

fn (mut c Check) limit(what string, text string, most int, advice string) {
	length := text.runes().len
	if length > most {
		c.fail('${what} has ${thousands(length)} characters; Slack allows ${thousands(most)}${advice}')
	}
}

fn (mut c Check) count(what string, count int, least int, most int) {
	if count < least || count > most {
		c.fail('has ${count} ${what}; Slack allows ${least} to ${most}')
	}
}

fn (mut c Check) fail(problem string) {
	c.problems << c.place + ': ' + problem
}

// thousands writes n with commas between its thousands, such as 3,214.
fn thousands(n int) string {
	digits := n.str()
	mut out := []u8{}
	for i, d in digits.bytes() {
		if i > 0 && (digits.len - i) % 3 == 0 {
			out << `,`
		}
		out << d
	}
	return out.bytestr()
}
