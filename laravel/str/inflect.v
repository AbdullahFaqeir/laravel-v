module str

// The inflection rules are those of go-pluralize 0.2.1, the library the
// Go port answers with, so a table or a model has the same name in both.
// It follows the JavaScript pluralize library, with a few more rules.

struct Rule {
	pattern     Pattern
	replacement string
}

struct Inflector {
mut:
	plural_rules      []Rule
	singular_rules    []Rule
	uncountables      map[string]bool
	irregular_plurals map[string]string
	irregular_singles map[string]string
}

const irregular_rules = [
	// Pronouns.
	['i', 'we'],
	['me', 'us'],
	['he', 'they'],
	['she', 'they'],
	['them', 'them'],
	['myself', 'ourselves'],
	['yourself', 'yourselves'],
	['itself', 'themselves'],
	['herself', 'themselves'],
	['himself', 'themselves'],
	['themself', 'themselves'],
	['is', 'are'],
	['was', 'were'],
	['has', 'have'],
	['this', 'these'],
	['that', 'those'],
	['my', 'our'],
	['its', 'their'],
	['his', 'their'],
	['her', 'their'],
	// Words ending in with a consonant and `o`.
	['echo', 'echoes'],
	['dingo', 'dingoes'],
	['volcano', 'volcanoes'],
	['tornado', 'tornadoes'],
	['torpedo', 'torpedoes'],
	// Ends with `us`.
	['genus', 'genera'],
	['viscus', 'viscera'],
	// Ends with `ma`.
	['stigma', 'stigmata'],
	['stoma', 'stomata'],
	['dogma', 'dogmata'],
	['lemma', 'lemmata'],
	['schema', 'schemata'],
	['anathema', 'anathemata'],
	// Other irregular rules.
	['ox', 'oxen'],
	['axe', 'axes'],
	['die', 'dice'],
	['yes', 'yeses'],
	['foot', 'feet'],
	['eave', 'eaves'],
	['goose', 'geese'],
	['tooth', 'teeth'],
	['quiz', 'quizzes'],
	['human', 'humans'],
	['proof', 'proofs'],
	['carve', 'carves'],
	['valve', 'valves'],
	['looey', 'looies'],
	['thief', 'thieves'],
	['groove', 'grooves'],
	['pickaxe', 'pickaxes'],
	['passerby', 'passersby'],
	['canvas', 'canvases'],
	['sms', 'sms'],
]

const plural_rules = [
	[r's?$', 's'],
	[r'[^\u0000-\u007F]$', '$0'],
	[r'([^aeiou]ese)$', '$1'],
	[r'(ax|test)is$', '$1es'],
	[r'(alias|[^aou]us|t[lm]as|gas|ris)$', '$1es'],
	[r'(e[mn]u)s?$', '$1s'],
	[r'([^l]ias|[aeiou]las|[ejzr]as|[iu]am)$', '$1'],
	[r'(alumn|syllab|vir|radi|nucle|fung|cact|stimul|termin|bacill|foc|uter|loc|strat)(?:us|i)$', '$1i'],
	[r'(alumn|alg|vertebr)(?:a|ae)$', '$1ae'],
	[r'(seraph|cherub)(?:im)?$', '$1im'],
	[r'(her|at|gr)o$', '$1oes'],
	[r'(agend|addend|millenni|dat|extrem|bacteri|desiderat|strat|candelabr|errat|ov|symposi|curricul|automat|quor)(?:a|um)$', '$1a'],
	[r'(apheli|hyperbat|periheli|asyndet|noumen|phenomen|criteri|organ|prolegomen|hedr|automat)(?:a|on)$', '$1a'],
	[r'sis$', 'ses'],
	[r'(?:(kni|wi|li)fe|(ar|l|ea|eo|oa|hoo)f)$', '$1$2ves'],
	[r'([^aeiouy]|qu)y$', '$1ies'],
	[r'([^ch][ieo][ln])ey$', '$1ies'],
	[r'(x|ch|ss|sh|zz)$', '$1es'],
	[r'(matr|cod|mur|sil|vert|ind|append)(?:ix|ex)$', '$1ices'],
	[r'\b((?:tit)?m|l)(?:ice|ouse)$', '$1ice'],
	[r'(pe)(?:rson|ople)$', '$1ople'],
	[r'(child)(?:ren)?$', '$1ren'],
	[r'eaux$', '$0'],
	[r'm[ae]n$', 'men'],
	[r'^thou$', 'you'],
]

const singular_rules = [
	[r's$', ''],
	[r'(ss)$', '$1'],
	[r'(wi|kni|(?:after|half|high|low|mid|non|night|[^\w]|^)li)ves$', '$1fe'],
	[r'(ar|(?:wo|[ae])l|[eo][ao])ves$', '$1f'],
	[r'ies$', 'y'],
	[r'(dg|ss|ois|lk|ok|wn|mb|th|ch|ec|oal|is|ck|ix|sser|ts|wb)ies$', '$1ie'],
	[r'\b(l|(?:neck|cross|hog|aun)?t|coll|faer|food|gen|goon|group|hipp|junk|vegg|(?:pork)?p|charl|calor|cut)ies$', '$1ie'],
	[r'\b(mon|smil)ies$', '$1ey'],
	[r'\b((?:tit)?m|l)ice$', '$1ouse'],
	[r'(seraph|cherub)im$', '$1'],
	[r'(x|ch|ss|sh|zz|tto|go|cho|alias|[^aou]us|t[lm]as|gas|(?:her|at|gr)o|[aeiou]ris)(?:es)?$', '$1'],
	[r'(analy|diagno|parenthe|progno|synop|the|empha|cri|ne)(?:sis|ses)$', '$1sis'],
	[r'(movie|twelve|abuse|e[mn]u)s$', '$1'],
	[r'(test)(?:is|es)$', '$1is'],
	[r'(alumn|syllab|vir|radi|nucle|fung|cact|stimul|termin|bacill|foc|uter|loc|strat)(?:us|i)$', '$1us'],
	[r'(agend|addend|millenni|dat|extrem|bacteri|desiderat|strat|candelabr|errat|ov|symposi|curricul|quor)a$', '$1um'],
	[r'(apheli|hyperbat|periheli|asyndet|noumen|phenomen|criteri|organ|prolegomen|hedr|automat)a$', '$1on'],
	[r'(alumn|alg|vertebr)ae$', '$1a'],
	[r'(cod|mur|sil|vert|ind)ices$', '$1ex'],
	[r'(matr|append)ices$', '$1ix'],
	[r'(pe)(rson|ople)$', '$1rson'],
	[r'(child)ren$', '$1'],
	[r'(eau)x?$', '$1'],
	[r'men$', 'man'],
]

// Singular words with no plurals.
const uncountable_words = ['adulthood', 'advice', 'agenda', 'aid', 'aircraft', 'alcohol', 'ammo',
	'analytics', 'anime', 'athletics', 'audio', 'bison', 'blood', 'bream', 'buffalo', 'butter',
	'carp', 'cash', 'chassis', 'chess', 'clothing', 'cod', 'commerce', 'cooperation', 'corps',
	'debris', 'diabetes', 'digestion', 'elk', 'energy', 'equipment', 'excretion', 'expertise',
	'firmware', 'flounder', 'fun', 'gallows', 'garbage', 'graffiti', 'hardware', 'headquarters',
	'health', 'herpes', 'highjinks', 'homework', 'housework', 'information', 'jeans', 'justice',
	'kudos', 'labour', 'literature', 'machinery', 'mackerel', 'mail', 'media', 'mews', 'moose',
	'music', 'mud', 'manga', 'news', 'only', 'personnel', 'pike', 'plankton', 'pliers', 'police',
	'pollution', 'premises', 'rain', 'research', 'rice', 'salmon', 'scissors', 'series', 'sewage',
	'shambles', 'shrimp', 'software', 'staff', 'swine', 'tennis', 'traffic',
	'transportation', 'trout', 'tuna', 'wealth', 'welfare', 'whiting', 'wildebeest', 'wildlife',
	'you']

// Endings of words that don't change: pokémon, chinese, deer, fish,
// measles, carnivorous, chickenpox and sheep.
const uncountable_patterns = [r'pok[eé]mon$', r'[^aeiou]ese$', r'deer$', r'fish$', r'measles$',
	r'o[iu]s$', r'pox$', r'sheep$']

const inflector = new_inflector()

fn new_inflector() Inflector {
	mut inf := Inflector{}
	for pair in irregular_rules {
		inf.irregular_singles[pair[0]] = pair[1]
		inf.irregular_plurals[pair[1]] = pair[0]
	}
	for pair in plural_rules {
		inf.plural_rules << Rule{compile(pair[0]), pair[1]}
	}
	for pair in singular_rules {
		inf.singular_rules << Rule{compile(pair[0]), pair[1]}
	}
	for word in uncountable_words {
		inf.uncountables[word] = true
	}
	for source in uncountable_patterns {
		inf.plural_rules << Rule{compile(source), '$0'}
		inf.singular_rules << Rule{compile(source), '$0'}
	}
	return inf
}

fn lower_runes(text []rune) []rune {
	return text.map(it.to_lower())
}

fn upper_runes(text []rune) []rune {
	return text.map(it.to_upper())
}

// restore_case gives a token the case of the word it replaces: the same,
// lower, upper, or a capital first.
fn restore_case(word []rune, token []rune) []rune {
	if word == token {
		return token
	}
	if word == lower_runes(word) {
		return lower_runes(token)
	}
	if word == upper_runes(word) {
		return upper_runes(token)
	}
	if word.len > 0 && word[0] == word[0].to_upper() {
		if token.len == 0 {
			return token
		}
		mut out := [token[0].to_upper()]
		out << lower_runes(token[1..])
		return out
	}
	return lower_runes(token)
}

// interpolate fills $1 and its like in a replacement with what the
// pattern's groups matched; $0 is the whole match.
fn interpolate(replacement string, word []rune, found Found) []rune {
	text := replacement.runes()
	mut out := []rune{}
	mut i := 0
	for i < text.len {
		if text[i] == `$` && i + 1 < text.len && text[i + 1] >= `0` && text[i + 1] <= `9` {
			mut number := int(text[i + 1] - `0`)
			i += 2
			if i < text.len && text[i] >= `0` && text[i] <= `9` {
				number = number * 10 + int(text[i] - `0`)
				i++
			}
			if number == 0 {
				out << word[found.start..found.end]
			} else if number < found.starts.len && found.starts[number] >= 0 {
				out << word[found.starts[number]..found.ends[number]]
			}
			continue
		}
		out << text[i]
		i++
	}
	return out
}

fn replace_with(word []rune, rule Rule, found Found) []rune {
	result := interpolate(rule.replacement, word, found)
	matched := word[found.start..found.end]
	mut out := word[..found.start].clone()
	if matched.len == 0 {
		// An ending is added: it takes the case of the letter before it.
		before := if found.start > 0 { [word[found.start - 1]] } else { []rune{} }
		out << restore_case(before, result)
	} else {
		out << restore_case(matched, result)
	}
	out << word[found.end..]
	return out
}

fn (inf &Inflector) sanitize(token string, word []rune, rules []Rule) []rune {
	if token.len == 0 || token in inf.uncountables {
		return word
	}
	// The last rule that matches is the one that applies.
	for i := rules.len - 1; i >= 0; i-- {
		if found := rules[i].pattern.search(word) {
			return replace_with(word, rules[i], found)
		}
	}
	return word
}

fn (inf &Inflector) change(word string, to_plural bool) string {
	runes := word.runes()
	token_runes := lower_runes(runes)
	token := token_runes.string()
	keep := if to_plural { inf.irregular_plurals } else { inf.irregular_singles }
	replace := if to_plural { inf.irregular_singles } else { inf.irregular_plurals }
	if token in keep {
		return restore_case(runes, token_runes).string()
	}
	if other := replace[token] {
		return restore_case(runes, other.runes()).string()
	}
	rules := if to_plural { inf.plural_rules } else { inf.singular_rules }
	return inf.sanitize(token, runes, rules).string()
}
