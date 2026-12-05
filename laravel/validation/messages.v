module validation

import strings
import laravel.unicode

fn (mut r Run) message(field Field, failure Failure) string {
	text := if failure.message != '' {
		failure.message
	} else {
		default_message(failure.rule, field.kind())
	}
	label := field.label()
	mut values := field.positions()
	values['attribute'] = label
	values['Attribute'] = upper_first(label)
	values['ATTRIBUTE'] = go_to_upper(label)
	for key, value in failure.replace {
		values[key] = value
	}
	return replace(text, values)
}

// positions returns the :index and :position of the list item that holds
// the field, counted from 0 and from 1, or nothing outside a list.
fn (f Field) positions() map[string]string {
	mut values := map[string]string{}
	for star in f.stars {
		if index := atoi(star) {
			values['index'] = star
			values['position'] = (index + 1).str()
			break
		}
	}
	return values
}

// replace fills in each :name placeholder in text with values[name]. The
// longest placeholder goes first, so :values isn't read as :value, and one
// pass replaces them all, so a value that holds a placeholder stays as it
// is.
pub fn replace(text string, values map[string]string) string {
	mut names := values.keys()
	names.sort_with_compare(fn (a &string, b &string) int {
		if a.len != b.len {
			return b.len - a.len
		}
		return compare_strings(*a, *b)
	})
	if names.len == 0 {
		return text
	}
	mut b := strings.new_builder(text.len)
	mut i := 0
	outer: for i < text.len {
		if text[i] == `:` {
			for name in names {
				if has_at(text, i + 1, name) {
					b.write_string(values[name] or { '' })
					i += name.len + 1
					continue outer
				}
			}
		}
		b.write_u8(text[i])
		i++
	}
	return b.str()
}

// has_at reports whether text holds word at byte i.
fn has_at(text string, i int, word string) bool {
	if i + word.len > text.len {
		return false
	}
	for k in 0 .. word.len {
		if text[i + k] != word[k] {
			return false
		}
	}
	return true
}

fn default_message(rule string, kind Kind) string {
	if text := default_messages[rule + '.' + kind.message_key()] {
		return text
	}
	if text := default_messages[rule] {
		return text
	}
	return 'The :attribute field is invalid.'
}

// upper_first uppercases the first character of text.
fn upper_first(text string) string {
	if text == '' {
		return text
	}
	_, size := decode_rune(text, 0)
	if size >= text.len {
		return go_to_upper(text)
	}
	return go_to_upper(text[..size]) + text[size..]
}

// go_to_upper uppercases text, as Go's strings.ToUpper does.
pub fn go_to_upper(text string) string {
	mut b := strings.new_builder(text.len)
	for r in runes_of(text) {
		b.write_string(encode_rune(unicode.to_upper(r)))
	}
	return b.str()
}

// go_to_lower lowercases text, as Go's strings.ToLower does.
pub fn go_to_lower(text string) string {
	mut b := strings.new_builder(text.len)
	for r in runes_of(text) {
		b.write_string(encode_rune(unicode.to_lower(r)))
	}
	return b.str()
}

fn (r &Run) label_of(path string, segments []string) string {
	for entry in r.labels {
		if matches_scoped_pattern(entry.base, entry.pattern, segments) {
			return entry.text
		}
	}
	return default_label(path, segments)
}

fn (r &Run) invalid_message(segments []string) ?string {
	for entry in r.invalid_msgs {
		if matches_scoped_pattern(entry.base, entry.pattern, segments) {
			return entry.text
		}
	}
	return none
}

// default_label returns the field's path in lowercase words, so last_name
// and lastName read "last name". A path into a list, such as
// items.2.quantity, stays as it is, as in Laravel.
pub fn default_label(path string, segments []string) string {
	for segment in segments {
		if is_index(segment) {
			return path
		}
	}
	mut label := strings.new_builder(path.len + 4)
	mut i := 0
	for i < path.len {
		mut r, size := decode_rune(path, i)
		if i > 0 && r >= `A` && r <= `Z` {
			label.write_u8(` `)
		}
		if r == `_` {
			r = ` `
		}
		if r == rune_error && size == 1 {
			label.write_string(encode_rune(rune_error))
		} else {
			label.write_string(encode_rune(r))
		}
		i += size
	}
	return go_to_lower(label.str())
}
