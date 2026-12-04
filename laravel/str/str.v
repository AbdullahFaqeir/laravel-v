// Module str has helpers for the names Laravel derives by convention.
module str

import encoding.utf8

fn is_upper(r rune) bool {
	return r != r.to_lower()
}

fn is_lower(r rune) bool {
	return r != r.to_upper()
}

fn is_word_rune(r rune) bool {
	return utf8.is_letter(r) || (r >= `0` && r <= `9`) || utf8.is_number(r)
}

// split breaks a name into its words, at spaces, underscores, dashes, and
// where a capital starts a word: BlogPost, blog_post, and "blog post" are
// all blog and post. Capitals in a row stay together, so UserID is User
// and ID.
pub fn split(s string) []string {
	mut words := []string{}
	mut word := []rune{}
	runes := s.runes()
	for i, r in runes {
		if !is_word_rune(r) {
			if word.len > 0 {
				words << word.string()
				word = []rune{}
			}
			continue
		}
		starts_word := is_upper(r) && i > 0 && word.len > 0 && (is_lower(runes[i - 1])
			|| (runes[i - 1] >= `0` && runes[i - 1] <= `9`) || (i + 1 < runes.len
			&& is_lower(runes[i + 1])))
		if starts_word {
			words << word.string()
			word = []rune{}
		}
		word << r
	}
	if word.len > 0 {
		words << word.string()
	}
	return words
}

fn lower(s string) string {
	return s.runes().map(it.to_lower()).string()
}

fn upper(s string) string {
	return s.runes().map(it.to_upper()).string()
}

// upper_first makes a string's first letter a capital.
pub fn upper_first(s string) string {
	runes := s.runes()
	if runes.len == 0 {
		return s
	}
	mut out := [runes[0].to_title()]
	out << runes[1..]
	return out.string()
}

// snake turns a name into snake case: BlogPost and blogPost become blog_post.
pub fn snake(s string) string {
	return split(s).map(lower(it)).join('_')
}

// plural returns the English plural of a word: categories for category,
// children for child. A word that is plural already, one that has no
// plural, such as sheep, and one that ends in a letter outside ASCII, such
// as café, come back as they are. With a count, the word comes back
// unchanged when the count is 1 or -1:
//
//	'${comments.len} ${str.plural('comment', comments.len)}'
//
// Only the last word of a name changes, so BlogPost becomes BlogPosts.
pub fn plural(word string, count ...int) string {
	if count.len > 0 && (count[0] == 1 || count[0] == -1) {
		return word
	}
	return inflect(word, true)
}

// singular returns the English singular of a word: person for people, and
// blog_post for blog_posts.
pub fn singular(word string) string {
	return inflect(word, false)
}

// inflect changes the last word of a name, and keeps its case.
fn inflect(name string, to_plural bool) string {
	words := split(name)
	if words.len == 0 {
		return name
	}
	last := words[words.len - 1]
	i := name.last_index(last) or { return name }

	// split breaks an acronym's plural before its last capital (APIs is
	// AP and Is, CPUs is CP and Us), and that tail is a pronoun with a
	// plural of its own (is and are, us and me). Capitals side by side
	// with an s after them are an acronym that is plural already.
	if words.len >= 2 && is_plural_acronym(name, i, words[words.len - 2], last) {
		if to_plural {
			return name
		}
		return name[..i + last.len - 1] + name[i + last.len..]
	}

	changed := inflector.change(lower(last), to_plural)
	return name[..i] + match_case(changed, last) + name[i + last.len..]
}

fn is_plural_acronym(name string, last_index int, prev string, last string) bool {
	if last_index < prev.len || name[last_index - prev.len..last_index] != prev {
		return false
	}
	runes := last.runes()
	if runes.len != 2 || !is_upper(runes[0]) || runes[1] != `s` {
		return false
	}
	for r in prev.runes() {
		if !is_upper(r) {
			return false
		}
	}
	return prev != ''
}

// match_case gives a word the case of another: all capitals, a capital
// first, or as it is.
fn match_case(word string, like string) string {
	if like == upper(like) && like.len > 1 {
		return upper(word)
	}
	if is_upper(like.runes()[0]) {
		return upper_first(word)
	}
	return word
}
