// Module str has helpers for the names Laravel derives by convention.
module str

// snake turns a name into snake case: BlogPost and blogPost become blog_post.
pub fn snake(s string) string {
	mut out := []u8{cap: s.len + 4}
	for i, ch in s.bytes() {
		if ch.is_capital() {
			prev_lower := i > 0 && ((s[i - 1].is_letter() && !s[i - 1].is_capital()) || s[i - 1].is_digit())
			next_lower := i + 1 < s.len && s[i + 1].is_letter() && !s[i + 1].is_capital()
			if i > 0 && s[i - 1] != `_` && (prev_lower || next_lower) {
				out << `_`
			}
			out << ch + 32
		} else if ch == ` ` || ch == `-` {
			out << `_`
		} else {
			out << ch
		}
	}
	return out.bytestr()
}

const irregular = {
	'person': 'people'
	'child':  'children'
	'man':    'men'
	'woman':  'women'
	'foot':   'feet'
	'tooth':  'teeth'
	'mouse':  'mice'
	'goose':  'geese'
}

const uncountable = ['data', 'equipment', 'information', 'money', 'news', 'series', 'sheep', 'species',
	'fish', 'media', 'metadata', 'audio', 'feedback']

// plural returns a word's plural: post is posts, category is categories,
// box is boxes, person is people. It covers the common English rules.
pub fn plural(word string) string {
	lower := word.to_lower()
	if lower in uncountable || word == '' {
		return word
	}
	if p := irregular[lower] {
		return word[..1] + p[1..]
	}
	if lower.ends_with('y') && lower.len > 1 && lower[lower.len - 2] !in [`a`, `e`, `i`, `o`, `u`] {
		return word[..word.len - 1] + 'ies'
	}
	if lower.ends_with('s') || lower.ends_with('x') || lower.ends_with('z') || lower.ends_with('ch')
		|| lower.ends_with('sh') {
		return word + 'es'
	}
	if lower.ends_with('fe') {
		return word[..word.len - 2] + 'ves'
	}
	if lower.ends_with('f') && !lower.ends_with('ff') && !lower.ends_with('roof') && !lower.ends_with('chief') {
		return word[..word.len - 1] + 'ves'
	}
	return word + 's'
}

// singular returns a word's singular, the reverse of plural for the same
// common rules.
pub fn singular(word string) string {
	lower := word.to_lower()
	if lower in uncountable || word == '' {
		return word
	}
	for one, many in irregular {
		if lower == many {
			return word[..1] + one[1..]
		}
	}
	if lower.ends_with('ies') && lower.len > 3 {
		return word[..word.len - 3] + 'y'
	}
	if lower.ends_with('ves') && lower.len > 3 {
		return word[..word.len - 3] + 'f'
	}
	if lower.ends_with('ses') || lower.ends_with('xes') || lower.ends_with('zes')
		|| lower.ends_with('ches') || lower.ends_with('shes') {
		return word[..word.len - 2]
	}
	if lower.ends_with('s') && !lower.ends_with('ss') {
		return word[..word.len - 1]
	}
	return word
}
