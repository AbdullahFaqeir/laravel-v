module str

// The Go port's str_test.go.

struct Case {
	name string
	got  string
	want string
}

fn test_strings() {
	cases := [
		Case{'Title', title('a nice title'), 'A Nice Title'},
		Case{'Title keeps apostrophes inside words', title('don\'t stop me now'), 'Don\'t Stop Me Now'},
		Case{'UpperFirst', upper_first('élan vital'), 'Élan vital'},
		Case{'Headline from studly case', headline('EmailNotificationSent'), 'Email Notification Sent'},
		Case{'Headline from snake case', headline('first_name'), 'First Name'},
		Case{'Snake keeps capitals in a row together', snake('UserID'), 'user_id'},
		Case{'Snake splits an acronym from the next word', snake('HTTPServer'), 'http_server'},
		Case{'Snake from words', snake('create posts-table'), 'create_posts_table'},
		Case{'Kebab', kebab('BlogPost'), 'blog-post'},
		Case{'Studly', studly('blog_post'), 'BlogPost'},
		Case{'Camel', camel('create_posts_table'), 'createPostsTable'},
		Case{'Slug', slug('  Hello   World!  '), 'hello-world'},
		Case{'Slug keeps accents', slug('Café au lait'), 'café-au-lait'},
		Case{'Limit cuts at characters', limit('The quick brown fox', 9), 'The quick...'},
		Case{'Limit counts characters, not bytes', limit('这是一段中文', 2), '这是...'},
		Case{'Limit leaves short text', limit('Short.', 9), 'Short.'},
		Case{'Words', words('Perfectly balanced, as all things should be.', 3), 'Perfectly balanced, as...'},
		Case{'Squish', squish('  laravel    framework  '), 'laravel framework'},
		Case{'Words keeps white space between kept words', words('  Taylor   Otwell  Laravel', 2), '  Taylor   Otwell...'},
		Case{'Words of none', words('Taylor', 0), '...'},
		Case{'LowerFirst', lower_first('Élan'), 'élan'},
		Case{'SlugWith', slug_with('Hello World!', '_'), 'hello_world'},
		Case{'ASCII', ascii('Ünïcödé Straße'), 'Unicode Strasse'},
		Case{'ASCII transliterates Cyrillic', ascii('Привет, мир'), 'Privet, mir'},
		Case{'ASCII drops what it doesn\'t know', ascii('日本 café'), ' cafe'},
		Case{'After', after('app/Http/Kernel', '/'), 'Http/Kernel'},
		Case{'After without a match', after('hannah', 'xxxx'), 'hannah'},
		Case{'After an empty search', after('hannah', ''), 'hannah'},
		Case{'AfterLast', after_last('app/Http/Kernel', '/'), 'Kernel'},
		Case{'Before', before('ééé hannah', 'n'), 'ééé ha'},
		Case{'Before without a match', before('hannah', 'xxxx'), 'hannah'},
		Case{'BeforeLast', before_last('ééé hannah', 'n'), 'ééé han'},
		Case{'Between', between('[a] and [b]', '[', ']'), 'a] and [b'},
		Case{'Between without a start', between('abc', 'x', 'c'), 'ab'},
		Case{'Between with an empty end', between('abc', 'a', ''), 'abc'},
		Case{'BetweenFirst', between_first('[a] and [b]', '[', ']'), 'a'},
		Case{'Take counts characters', take('这是一段中文', 2), '这是'},
		Case{'Take more than there is', take('abc', 10), 'abc'},
		Case{'Start adds a prefix', start('this/string', '/'), '/this/string'},
		Case{'Start keeps one prefix', start('//this/string', '/'), '/this/string'},
		Case{'Finish keeps one cap', finish('this/string//', '/'), 'this/string/'},
		Case{'ReplaceLast', replace_last('the fox the dog', 'the', 'a'), 'the fox a dog'},
		Case{'ReplaceLast of nothing', replace_last('abc', '', 'x'), 'abc'},
		Case{'ReplaceStart', replace_start('Hello World Hello', 'Hello', 'Hi'), 'Hi World Hello'},
		Case{'ReplaceStart elsewhere', replace_start('World Hello', 'Hello', 'Hi'), 'World Hello'},
		Case{'ReplaceEnd', replace_end('Hello World World', 'World', 'Laravel'), 'Hello World Laravel'},
		Case{'Swap', swap('Tacos are great!', {'Tacos': 'Burritos', 'great': 'fantastic'}), 'Burritos are fantastic!'},
		Case{'Swap never replaces a replacement', swap('ab', {'a': 'b', 'b': 'a'}), 'ba'},
		Case{'Swap tries longer keys first', swap('abc', {'a': 'x', 'ab': 'y'}), 'yc'},
		Case{'Swap skips an empty key', swap('abc', {'': 'x'}), 'abc'},
		Case{'LimitWith', limit_with('The quick brown fox', 9, ' →'), 'The quick →'},
		Case{'WordsWith', words_with('Taylor\nOtwell', 1, ' (more)'), 'Taylor (more)'},
		Case{'WordWrap', word_wrap('The quick brown fox', 10), 'The quick\nbrown fox'},
		Case{'WordWrap keeps a long word whole', word_wrap('A very long woooooooooooord.', 8), 'A very\nlong\nwoooooooooooord.'},
		Case{'WordWrap keeps line breaks', word_wrap('Hello\nthe world', 5), 'Hello\nthe\nworld'},
		Case{'PadStart', pad_start('42', 5, `0`), '00042'},
		Case{'PadEnd', pad_end('Alien', 10, `-`), 'Alien-----'},
		Case{'PadBoth puts the extra one at the end', pad_both('Alien', 10, `_`), '__Alien___'},
		Case{'PadBoth counts characters', pad_both('❤MultiByte☆', 13, `❤`), '❤❤MultiByte☆❤'},
		Case{'PadStart leaves long text', pad_start('Alien', 3, `-`), 'Alien'},
		Case{'Mask to the end', mask('taylor@email.com', `*`, 3), 'tay*************'},
		Case{'Mask a length', mask('taylor@email.com', `*`, 2, 3), 'ta***r@email.com'},
		Case{'Mask from the end', mask('taylor@example.com', `*`, -11, 3), 'taylor@***mple.com'},
		Case{'Mask all but the end', mask('4242424242424242', `*`, 0, -4), '************4242'},
		Case{'Mask counts characters', mask('这是一段中文', `*`, 1, 2), '这**段中文'},
		Case{'Mask past the end', mask('short', `*`, 10), 'short'},
		Case{'Deduplicate', deduplicate(' laravel   php  framework ', ` `), ' laravel php framework '},
		Case{'Deduplicate a letter', deduplicate('whaaat', `a`), 'what'},
		Case{'Deduplicate wide characters', deduplicate('ムだだム', `だ`), 'ムだム'},
		Case{'Digits', digits('(555) 123-4567'), '5551234567'},
	]
	mut problems := []string{}
	for c in cases {
		if c.got != c.want {
			problems << '${c.name}: got "${c.got}", want "${c.want}"'
		}
	}
	assert problems.len == 0, problems.join('\n')
}

fn test_split_upper() {
	for s, want in {
		'laravelFramework':          ['laravel', 'Framework']
		'LaravelPHPFramework':       ['Laravel', 'P', 'H', 'P', 'Framework']
		'ÖffentlicheÜberraschungen': ['Öffentliche', 'Überraschungen']
		'Laravel_p_h_p_framework':   ['Laravel_p_h_p_framework']
		'':                          []string{}
	} {
		assert split_upper(s) == want, '${s}: ${split_upper(s)}'
	}
}

fn test_word_count() {
	assert word_count(' Hello   world \n') == 2
}

struct ExcerptCase {
	s      string
	phrase string
	radius int
	want   string
}

fn test_excerpt() {
	for c in [
		ExcerptCase{'This is my name', 'my', 3, '...is my na...'},
		ExcerptCase{'This is my name', 'name', 3, '...my name'},
		ExcerptCase{'This is my name', 'This', 3, 'This is...'},
		ExcerptCase{'This is my name', 'MY', 3, '...is my na...'},
		ExcerptCase{'This is my name', 'my', 100, 'This is my name'},
		ExcerptCase{'This is my name', '', 4, 'This...'},
		ExcerptCase{'This is my name', 'my', 0, '...my...'},
		ExcerptCase{'This is my name', 'my', -3, '...my...'},
		ExcerptCase{'Ölçü birimi', 'birimi', 2, '...ü birimi'},
	] {
		got := excerpt(c.s, c.phrase, c.radius) or { 'none' }
		assert got == c.want, '${c.s} ${c.phrase} ${c.radius}: ${got}'
	}
	if got := excerpt('This is my name', 'nothing', 3) {
		assert false, 'found ${got} in text without the phrase'
	}
}

struct ResemblesCase {
	pattern string
	s       string
	want    bool
}

fn test_resembles() {
	for c in [
		ResemblesCase{'/', '/', true},
		ResemblesCase{'/', ' /', false},
		ResemblesCase{'*/', '/a/', true},
		ResemblesCase{'/*', '/', true},
		ResemblesCase{'*', '', true},
		ResemblesCase{'git *', 'git log\nmain', true},
		ResemblesCase{'foo/*/baz', 'foo/bar/baz', true},
		ResemblesCase{'foo/*/baz', 'foo/bar/qux', false},
		ResemblesCase{'*.dev', 'app.test.dev', true},
		ResemblesCase{'a*b*c', 'aXbYc', true},
		ResemblesCase{'a*b*c', 'aXbY', false},
		ResemblesCase{'Foo', 'foo', false},
		ResemblesCase{'blah/baz', 'blah/baz/foo', false},
		ResemblesCase{'ä*', 'ä/', true},
	] {
		assert resembles(c.s, c.pattern) == c.want, '${c.s} ${c.pattern}'
	}
}
