module str

// The Go port's str text helpers. Lengths, positions and widths count
// characters (runes), not bytes.

// is_space is Go's unicode.IsSpace.
fn is_space(r rune) bool {
	return match r {
		`\t`, `\n`, `\v`, `\f`, `\r`, ` `, 0x85, 0xa0, 0x1680, 0x2028, 0x2029, 0x202f, 0x205f,
		0x3000 {
			true
		}
		else {
			r >= 0x2000 && r <= 0x200a
		}
	}
}

fn trim_space_right(s string) string {
	runes := s.runes()
	mut end := runes.len
	for end > 0 && is_space(runes[end - 1]) {
		end--
	}
	return runes[..end].string()
}

fn trim_space_left(s string) string {
	runes := s.runes()
	mut start := 0
	for start < runes.len && is_space(runes[start]) {
		start++
	}
	return runes[start..].string()
}

// fields splits s at runs of white space, as Go's strings.Fields.
fn fields(s string) []string {
	mut out := []string{}
	mut word := []rune{}
	for r in s.runes() {
		if is_space(r) {
			if word.len > 0 {
				out << word.string()
				word = []rune{}
			}
			continue
		}
		word << r
	}
	if word.len > 0 {
		out << word.string()
	}
	return out
}

// title capitalizes the first letter of each word: a nice title becomes
// A Nice Title, and don't stays Don't.
pub fn title(s string) string {
	mut runes := s.runes()
	for i, r in runes {
		if i == 0 || (!is_word_rune(runes[i - 1]) && runes[i - 1] != `'` && runes[i - 1] != `’`) {
			runes[i] = r.to_title()
		}
	}
	return runes.string()
}

// headline turns a name in any case into words for a heading:
// EmailNotificationSent and email_notification_sent become Email
// Notification Sent.
pub fn headline(s string) string {
	return split(s).map(upper_first(lower(it))).join(' ')
}

// split_upper splits s before each capital: laravelFramework is laravel
// and Framework, and LaravelAPI is Laravel, A, P and I.
pub fn split_upper(s string) []string {
	mut pieces := []string{}
	runes := s.runes()
	mut start := 0
	for i, r in runes {
		if is_upper(r) && i > start {
			pieces << runes[start..i].string()
			start = i
		}
	}
	if start < runes.len {
		pieces << runes[start..].string()
	}
	return pieces
}

// slug turns s into a lowercase URL slug joined by dashes: Hello World!
// becomes hello-world, and Café keeps its accent; pass it through ascii
// first for an ASCII slug.
pub fn slug(s string) string {
	return slug_with(s, '-')
}

// slug_with is slug with its words joined by separator.
pub fn slug_with(s string, separator string) string {
	mut words := []string{}
	mut word := []rune{}
	for r in s.runes() {
		if !is_word_rune(r) {
			if word.len > 0 {
				words << lower(word.string())
				word = []rune{}
			}
			continue
		}
		word << r
	}
	if word.len > 0 {
		words << lower(word.string())
	}
	return words.join(separator)
}

// limit cuts s to n characters, and adds ... when it cut any: The quick
// brown fox limited to 9 is The quick...
pub fn limit(s string, n int) string {
	return limit_with(s, n, '...')
}

// limit_with is limit with end in place of the dots.
pub fn limit_with(s string, n int, end string) string {
	runes := s.runes()
	if runes.len <= n {
		return s
	}
	return trim_space_right(runes[..if n > 0 { n } else { 0 }].string()) + end
}

// words cuts s to n words, and adds ... when it cut any, keeping the
// white space between the words it keeps.
pub fn words(s string, n int) string {
	return words_with(s, n, '...')
}

// words_with is words with end in place of the dots.
pub fn words_with(s string, n int, end string) string {
	mut seen := 0
	mut in_word := false
	runes := s.runes()
	for i, r in runes {
		if is_space(r) {
			in_word = false
			continue
		}
		if !in_word {
			if seen == n {
				return trim_space_right(runes[..i].string()) + end
			}
			seen++
			in_word = true
		}
	}
	return s
}

// squish trims s and turns each run of white space inside it into one
// space.
pub fn squish(s string) string {
	return fields(s).join(' ')
}

// after is what follows the first search in s, or s when search is empty
// or isn't there: app/Http/Kernel after / is Http/Kernel.
pub fn after(s string, search string) string {
	if search == '' {
		return s
	}
	i := s.index(search) or { return s }
	return s[i + search.len..]
}

// after_last is what follows the last search in s, or s.
pub fn after_last(s string, search string) string {
	if search == '' {
		return s
	}
	i := s.last_index(search) or { return s }
	return s[i + search.len..]
}

// before is what comes before the first search in s, or s.
pub fn before(s string, search string) string {
	if search == '' {
		return s
	}
	i := s.index(search) or { return s }
	return s[..i]
}

// before_last is what comes before the last search in s, or s.
pub fn before_last(s string, search string) string {
	if search == '' {
		return s
	}
	i := s.last_index(search) or { return s }
	return s[..i]
}

// between is what lies between the first from and the last to after it:
// [a] and [b] between [ and ] is a] and [b. An empty delimiter returns s,
// and a missing one trims nothing on its side.
pub fn between(s string, from string, to string) string {
	if from == '' || to == '' {
		return s
	}
	return before_last(after(s, from), to)
}

// between_first is what lies between the first from and the first to
// after it: [a] and [b] gives a.
pub fn between_first(s string, from string, to string) string {
	if from == '' || to == '' {
		return s
	}
	return before(after(s, from), to)
}

// take is the first n characters of s, or '' for n of 0 or less.
pub fn take(s string, n int) string {
	if n <= 0 {
		return ''
	}
	runes := s.runes()
	if runes.len <= n {
		return s
	}
	return runes[..n].string()
}

// start makes s begin with one prefix: this/string and //this/string both
// become /this/string.
pub fn start(s string, prefix string) string {
	if prefix == '' {
		return s
	}
	mut rest := s
	for rest.starts_with(prefix) {
		rest = rest[prefix.len..]
	}
	return prefix + rest
}

// finish makes s end with one cap: this/string and this/string// both
// become this/string/.
pub fn finish(s string, cap string) string {
	if cap == '' {
		return s
	}
	mut rest := s
	for rest.ends_with(cap) {
		rest = rest[..rest.len - cap.len]
	}
	return rest + cap
}

// replace_last replaces the last search in s.
pub fn replace_last(s string, search string, replace string) string {
	if search == '' {
		return s
	}
	i := s.last_index(search) or { return s }
	return s[..i] + replace + s[i + search.len..]
}

// replace_start replaces search when s begins with it.
pub fn replace_start(s string, search string, replace string) string {
	if search != '' && s.starts_with(search) {
		return replace + s[search.len..]
	}
	return s
}

// replace_end replaces search when s ends with it.
pub fn replace_end(s string, search string, replace string) string {
	if search != '' && s.ends_with(search) {
		return s[..s.len - search.len] + replace
	}
	return s
}

// swap replaces each key of replacements with its value in one pass,
// longer keys first, so a replacement is never replaced again:
//
//	str.swap('Tacos are great!', {'Tacos': 'Burritos', 'great': 'fantastic'})
pub fn swap(s string, replacements map[string]string) string {
	mut keys := replacements.keys().filter(it != '')
	keys.sort_with_compare(fn (a &string, b &string) int {
		if a.len != b.len {
			return if a.len > b.len { -1 } else { 1 }
		}
		return if *a < *b {
			-1
		} else if *a > *b {
			1
		} else {
			0
		}
	})
	if keys.len == 0 {
		return s
	}
	mut out := []u8{cap: s.len}
	mut i := 0
	outer: for i < s.len {
		for key in keys {
			if s[i..].starts_with(key) {
				out << replacements[key].bytes()
				i += key.len
				continue outer
			}
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

// resembles reports whether s matches pattern, where * matches any
// characters, case-sensitively: posts/1/edit resembles posts/*.
pub fn resembles(s string, pattern string) bool {
	text, wild := s.runes(), pattern.runes()
	mut p, mut t := 0, 0
	mut star, mut star_text := -1, 0
	for t < text.len {
		if p < wild.len && wild[p] == `*` {
			star, star_text = p, t
			p++
		} else if p < wild.len && wild[p] == text[t] {
			p++
			t++
		} else if star >= 0 {
			star_text++
			p, t = star + 1, star_text
		} else {
			return false
		}
	}
	for p < wild.len && wild[p] == `*` {
		p++
	}
	return p == wild.len
}

// word_count is the number of words in s, between white space.
pub fn word_count(s string) int {
	return fields(s).len
}

// excerpt is the text around the first match of phrase in s, ignoring
// case, with up to radius characters on each side and ... where text is
// left out: This is my name around my with 3 is ...is my na... It's none
// when s doesn't hold phrase.
pub fn excerpt(s string, phrase string, radius int) ?string {
	runes := s.runes()
	start_at, end_at := index_fold(runes, phrase.runes()) or { return none }
	r := if radius > 0 { radius } else { 0 }

	before_text := trim_space_left(runes[..start_at].string()).runes()
	mut kept := trim_space_left(before_text[if before_text.len - r > 0 {
		before_text.len - r
	} else {
		0
	}..].string())
	if r == 0 {
		kept = ''
	}
	if kept != before_text.string() {
		kept = '...' + kept
	}

	after_text := trim_space_right(runes[end_at..].string()).runes()
	mut tail := trim_space_right(after_text[..if r < after_text.len {
		r
	} else {
		after_text.len
	}].string())
	if tail != after_text.string() {
		tail += '...'
	}
	return kept + runes[start_at..end_at].string() + tail
}

// index_fold returns the rune bounds of the first match of phrase in s,
// ignoring case.
fn index_fold(s []rune, phrase []rune) ?(int, int) {
	for i in 0 .. s.len + 1 {
		end := if i + phrase.len < s.len { i + phrase.len } else { s.len }
		if lower(s[i..end].string()) == lower(phrase.string()) {
			return i, end
		}
	}
	return none
}

// word_wrap breaks the lines of s at spaces so that each is at most width
// characters, where it can: a word longer than width keeps a line of its
// own.
pub fn word_wrap(s string, width int) string {
	mut lines := s.split('\n')
	for i, line in lines {
		mut wrapped := []string{}
		mut length := 0
		for j, word in line.split(' ') {
			word_length := word.runes().len
			if j > 0 {
				if length + 1 + word_length > width {
					wrapped << '\n'
					length = 0
				} else {
					wrapped << ' '
					length++
				}
			}
			wrapped << word
			length += word_length
		}
		lines[i] = wrapped.join('')
	}
	return lines.join('\n')
}

// pad_start puts pad before s until it's width characters: 42 to 5 with 0
// is 00042.
pub fn pad_start(s string, width int, pad rune) string {
	return pad.repeat(missing(s, width)) + s
}

// pad_end puts pad after s until it's width characters.
pub fn pad_end(s string, width int, pad rune) string {
	return s + pad.repeat(missing(s, width))
}

// pad_both pads both sides of s until it's width characters, with an odd
// one at the end: James to 10 with _ is __James___.
pub fn pad_both(s string, width int, pad rune) string {
	n := missing(s, width)
	return pad.repeat(n / 2) + s + pad.repeat(n - n / 2)
}

fn missing(s string, width int) int {
	n := width - s.runes().len
	return if n > 0 { n } else { 0 }
}

// mask replaces the characters of s from index to its end, or for length
// of them, with mask. A negative index counts from the end, and a negative
// length leaves that many at the end:
//
//	str.mask('taylor@example.com', `*`, 3)      // tay***************
//	str.mask('taylor@example.com', `*`, -11, 3) // taylor@***mple.com
//	str.mask('4242424242424242', `*`, 0, -4)    // ************4242
pub fn mask(s string, mask rune, index int, length ...int) string {
	mut runes := s.runes()
	mut from := index
	if from < 0 {
		from = if runes.len + from > 0 { runes.len + from } else { 0 }
	}
	mut end := runes.len
	if length.len > 0 && length[0] >= 0 {
		end = from + length[0]
	} else if length.len > 0 {
		end = runes.len + length[0]
	}
	for i := from; i < end && i < runes.len; i++ {
		runes[i] = mask
	}
	return runes.string()
}

// deduplicate turns each run of r in s into one r: The   Laravel with a
// space is The Laravel.
pub fn deduplicate(s string, r rune) string {
	mut out := []rune{}
	mut after_r := false
	for c in s.runes() {
		if c != r || !after_r {
			out << c
		}
		after_r = c == r
	}
	return out.string()
}

// digits keeps the ASCII digits of s: (555) 123-4567 is 5551234567.
pub fn digits(s string) string {
	return s.bytes().filter(it >= `0` && it <= `9`).bytestr()
}
