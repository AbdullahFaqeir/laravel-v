module console

import strings
import laravel.terminal

// markup writes text to standard output with its inline style tags
// rendered, and a newline. An opening tag combines attributes separated by
// semicolons, fg, bg and options separated by commas, and </> closes it:
//
//	c.markup('<fg=black;bg=cyan> Notice </> <fg=emerald-400;options=bold>Ready</>')
//
// Colors are ANSI names (red, bright-blue), Tailwind shades (emerald-400)
// or hex values (#ff8800), and fall back to the nearest a terminal shows.
// The options are bold, underscore, blink, reverse and conceal. Nested
// tags add to the style around them until their </>. A tag that isn't
// valid, and a </> that closes nothing, stay as text; write \< and \\ for
// a literal < and \. Escape sequences, and control characters but newlines
// and tabs, are removed. Without colors, such as off a terminal or with
// NO_COLOR, the text is written without its tags. Pass dynamic text
// through escape first.
pub fn (mut c Console) markup(text string) {
	c.line(render(text, c.out_colors))
}

// escape prepares dynamic text for markup: it escapes < and \, and removes
// escape sequences and control characters but newlines and tabs:
//
//	c.markup('<fg=sky-400>Hello, ' + console.escape(name) + '.</>')
pub fn escape(text string) string {
	mut b := strings.new_builder(text.len)
	for r in clean(text).runes() {
		if r == `\\` || r == `<` {
			b.write_u8(`\\`)
		}
		b.write_rune(r)
	}
	return b.str()
}

// clean removes escape sequences, and control characters but newlines and
// tabs, so text can't style the terminal itself.
fn clean(text string) string {
	mut b := strings.new_builder(text.len)
	for r in terminal.strip_escapes(text).runes() {
		if is_control(r) && r != `\n` && r != `\t` {
			continue
		}
		b.write_rune(r)
	}
	return b.str()
}

// is_control reports a control character, as Go's unicode.IsControl does:
// C0 and C1 controls and DEL.
fn is_control(r rune) bool {
	return r < 0x20 || (r >= 0x7f && r <= 0x9f)
}

// Style is the style a run of markup shows in.
struct Style {
	fg      ?MarkupColor
	bg      ?MarkupColor
	options []int
}

// MarkupColor is one of the 16 ANSI colors, or an RGB color.
struct MarkupColor {
	ansi int // -1 for an RGB color
	rgb  [3]u8
}

struct Opened {
	outer Style
	valid bool
}

// render returns markup as text styled for colors.
fn render(markup string, colors terminal.Colors) string {
	mut text := clean(markup)
	mut out := strings.new_builder(text.len)
	mut literal := strings.new_builder(text.len)
	mut current := Style{}
	mut stack := []Opened{}
	for text != '' {
		if text.len > 1 && text[0] == `\\` && (text[1] == `\\` || text[1] == `<`) {
			literal.write_u8(text[1])
			text = text[2..]
			continue
		}
		if text[0] != `<` {
			literal.write_u8(text[0])
			text = text[1..]
			continue
		}
		end := text.index_u8(`>`)
		if end < 0 {
			literal.write_string(text)
			break
		}
		tag := text[1..end]
		out.write_string(current.paint(literal.str(), colors))
		if tag == '/' && stack.len > 0 {
			last := stack.pop()
			if !last.valid {
				literal.write_string('</>')
			}
			current = last.outer
		} else if tag == '/' {
			literal.write_string('</>')
		} else {
			inner, valid := current.with(tag)
			stack << Opened{current, valid}
			if valid {
				current = inner
			} else {
				literal.write_string(text[..end + 1])
			}
		}
		text = text[end + 1..]
	}
	out.write_string(current.paint(literal.str(), colors))
	return out.str()
}

// with returns the style with a tag's attributes added, such as
// fg=red;options=bold, and whether the tag is valid.
fn (s Style) with(tag string) (Style, bool) {
	mut seen := map[string]bool{}
	mut fg := s.fg
	mut bg := s.bg
	mut options := s.options.clone()
	for attribute in tag.split(';') {
		if !attribute.contains('=') {
			return s, false
		}
		key := attribute.all_before('=')
		value := attribute.all_after('=')
		if seen[key] {
			return s, false
		}
		seen[key] = true
		match key {
			'fg', 'bg' {
				color := parse_color(value) or { return s, false }
				if key == 'fg' {
					fg = color
				} else {
					bg = color
				}
			}
			'options' {
				for option in value.split(',') {
					code := match option {
						'bold' { 1 }
						'underscore' { 4 }
						'blink' { 5 }
						'reverse' { 7 }
						'conceal' { 8 }
						else { return s, false }
					}
					options << code
				}
			}
			else {
				return s, false
			}
		}
	}
	return Style{
		fg:      fg
		bg:      bg
		options: options
	}, true
}

// paint returns text in the style, or as it is for plain output.
fn (s Style) paint(text string, colors terminal.Colors) string {
	if text == '' || colors == .plain || (s.fg == none && s.bg == none && s.options.len == 0) {
		return text
	}
	mut b := strings.new_builder(text.len + 16)
	if fg := s.fg {
		b.write_string(fg.sgr(false, colors))
	}
	if bg := s.bg {
		b.write_string(bg.sgr(true, colors))
	}
	for option in s.options {
		b.write_string('\x1b[${option}m')
	}
	return b.str() + text + '\x1b[0m'
}

// ansi_names are the 16 ANSI colors' names, in order.
const ansi_names = ['black', 'red', 'green', 'yellow', 'blue', 'magenta', 'cyan', 'white', 'gray',
	'bright-red', 'bright-green', 'bright-yellow', 'bright-blue', 'bright-magenta', 'bright-cyan',
	'bright-white']

// shades are the Tailwind shades in the order the palette lists them.
const shades = ['50', '100', '200', '300', '400', '500', '600', '700', '800', '900', '950']

fn rgb_of(n u32) [3]u8 {
	return [u8(n >> 16), u8(n >> 8), u8(n)]!
}

fn parse_color(value string) ?MarkupColor {
	i := ansi_names.index(value)
	if i >= 0 {
		return MarkupColor{
			ansi: i
		}
	}
	if value.starts_with('#') {
		mut hex := value[1..]
		if hex.len == 3 {
			hex = [hex[0], hex[0], hex[1], hex[1], hex[2], hex[2]].bytestr()
		}
		if hex.len != 6 || !hex.bytes().all(it.is_hex_digit()) {
			return none
		}
		return MarkupColor{
			ansi: -1
			rgb:  rgb_of(u32(hex.parse_uint(16, 32) or { return none }))
		}
	}
	dash := value.last_index('-') or { return none }
	values := palette[value[..dash]] or { return none }
	at := shades.index(value[dash + 1..])
	if at < 0 {
		return none
	}
	return MarkupColor{
		ansi: -1
		rgb:  rgb_of(values[at])
	}
}

// sgr returns the escape sequence that selects the color for the text, or
// its background, as colors can show it.
fn (c MarkupColor) sgr(background bool, colors terminal.Colors) string {
	layer := if background { 48 } else { 38 }
	mut index := c.ansi
	if index < 0 {
		match colors {
			.rgb {
				return '\x1b[${layer};2;${c.rgb[0]};${c.rgb[1]};${c.rgb[2]}m'
			}
			.indexed {
				return '\x1b[${layer};5;${nearest(c.rgb, 16, 255)}m'
			}
			else {}
		}
		index = nearest(c.rgb, 0, 15)
	}
	mut code := if index >= 8 { 90 + index - 8 } else { 30 + index }
	if background {
		code += 10
	}
	return '\x1b[${code}m'
}

// nearest returns the xterm color from first to last nearest to rgb.
fn nearest(rgb [3]u8, first int, last int) int {
	mut best, mut best_distance := first, -1
	for index in first .. last + 1 {
		mut distance := 0
		channels := xterm(index)
		for i in 0 .. 3 {
			d := int(channels[i]) - int(rgb[i])
			distance += d * d
		}
		if best_distance < 0 || distance < best_distance {
			best, best_distance = index, distance
		}
	}
	return best
}

// xterm returns the RGB of one of xterm's 256 colors.
fn xterm(index int) [3]u8 {
	ansi := [[u8(0), 0, 0], [u8(128), 0, 0], [u8(0), 128, 0], [u8(128), 128, 0],
		[u8(0), 0, 128], [u8(128), 0, 128], [u8(0), 128, 128], [u8(192), 192, 192],
		[u8(128), 128, 128], [u8(255), 0, 0], [u8(0), 255, 0], [u8(255), 255, 0],
		[u8(0), 0, 255], [u8(255), 0, 255], [u8(0), 255, 255], [u8(255), 255, 255]]
	levels := [u8(0), 95, 135, 175, 215, 255]
	if index < 16 {
		return [ansi[index][0], ansi[index][1], ansi[index][2]]!
	}
	if index < 232 {
		i := index - 16
		return [levels[i / 36], levels[i / 6 % 6], levels[i % 6]]!
	}
	gray := u8(8 + (index - 232) * 10)
	return [gray, gray, gray]!
}
