module broadcast

import laravel.jinja

// Channel names a WebSocket channel to broadcast on. Make one with public,
// private or presence, from its base name without the private- or
// presence- prefix, such as 'orders.42'.
//
// A channel's name may hold ASCII letters, digits, and _ - = @ , . ;, and
// its full name, with any prefix, at most 200 bytes. Broadcasting to an
// invalid channel fails.
pub struct Channel {
	kind Kind
	name string
}

// Kind says who may subscribe to a Channel.
pub enum Kind {
	// public lets anyone subscribe.
	public
	// private lets only the subscribers the application authorizes.
	private
	// presence authorizes subscribers as private does, and shares the list
	// of active subscribers with each member.
	presence
}

// public returns a channel anyone may subscribe to.
pub fn public(name string) Channel {
	return Channel{.public, name}
}

// private returns a channel whose subscribers the application authorizes.
// Pass its base name without the "private-" prefix, such as 'orders.42'.
pub fn private(name string) Channel {
	return Channel{.private, name}
}

// presence returns a channel that authorizes its subscribers and shares
// the active members with them. Pass its base name without the
// "presence-" prefix, such as 'teams.7'.
pub fn presence(name string) Channel {
	return Channel{.presence, name}
}

// kind returns who may subscribe to the channel.
pub fn (c Channel) kind() Kind {
	return c.kind
}

// name returns the channel's base name, without its "private-" or
// "presence-" prefix.
pub fn (c Channel) name() string {
	return c.name
}

// str returns the full name subscribers use, with its "private-" or
// "presence-" prefix when it has one, such as private-orders.42.
pub fn (c Channel) str() string {
	return match c.kind {
		.private { 'private-' + c.name }
		.presence { 'presence-' + c.name }
		.public { c.name }
	}
}

// json_value writes the channel as its full name, so it encodes as a JSON
// string.
pub fn (c Channel) json_value() jinja.Value {
	return jinja.from_str(c.str())
}

// parse_channel reads a channel from its full name, with any "private-"
// or "presence-" prefix. It fails when validate does.
pub fn parse_channel(name string) !Channel {
	c := if name.starts_with('private-') {
		private(name['private-'.len..])
	} else if name.starts_with('presence-') {
		presence(name['presence-'.len..])
	} else {
		public(name)
	}
	c.validate()!
	return c
}

// validate fails when the channel's name is empty, is over 200 bytes with
// its prefix, or holds characters other than ASCII letters, digits, and
// _ - = @ , . ;.
pub fn (c Channel) validate() ! {
	mut valid := c.name != '' && c.str().len <= 200
	for b in c.name.bytes() {
		if !valid {
			break
		}
		valid = is_alphanumeric(b) || b in '_-=@,.;'.bytes()
	}
	if !valid {
		return error('broadcast: the channel ${go_quote(c.str())} must contain ASCII letters, digits, or _ - = @ , . ;, up to 200 bytes with its prefix')
	}
}

fn is_alphanumeric(b u8) bool {
	return (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`)
}

// go_quote quotes s as Go's %q does for the text an error shows.
fn go_quote(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for c in s.bytes() {
		match c {
			`"`, `\\` {
				out << `\\`
				out << c
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			`\r` {
				out << `\\`
				out << `r`
			}
			else {
				if c < 0x20 || c == 0x7f {
					out << '\\x${c:02x}'.bytes()
				} else {
					out << c
				}
			}
		}
	}
	out << `"`
	return out.bytestr()
}
