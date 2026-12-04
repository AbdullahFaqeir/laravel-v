module str

// These are the Go port's tests of the same functions.

fn test_snake() {
	assert snake('BlogPost') == 'blog_post'
	assert snake('blogPost') == 'blog_post'
	assert snake('User') == 'user'
	assert snake('HTTPServer') == 'http_server'
	assert snake('user_id') == 'user_id'
	assert snake('Api2Client') == 'api2_client'
	assert snake('blog post') == 'blog_post'
	assert snake('blog-post') == 'blog_post'
	assert snake('UserID') == 'user_id'
	assert snake('') == ''
}

fn test_split() {
	assert split('BlogPost') == ['Blog', 'Post']
	assert split('blog_post') == ['blog', 'post']
	assert split('blog post') == ['blog', 'post']
	assert split('UserID') == ['User', 'ID']
	assert split('APIs') == ['AP', 'Is']
	assert split('') == []
}

fn test_plurals() {
	plurals := {
		'post':        'posts'
		'category':    'categories'
		'movie':       'movies'
		'cookie':      'cookies'
		'zombie':      'zombies'
		'day':         'days'
		'box':         'boxes'
		'status':      'statuses'
		'campus':      'campuses'
		'gas':         'gases'
		'canvas':      'canvases'
		'abuse':       'abuses'
		'hero':        'heroes'
		'photo':       'photos'
		'quiz':        'quizzes'
		'wolf':        'wolves'
		'knife':       'knives'
		'menu':        'menus'
		'criterion':   'criteria'
		'phenomenon':  'phenomena'
		'crisis':      'crises'
		'analysis':    'analyses'
		'matrix':      'matrices'
		'child':       'children'
		'Person':      'People'
		'salesperson': 'salespeople'
		'policeman':   'policemen'
		'human':       'humans'
		'news':        'news'
		'software':    'software'
		'wildlife':    'wildlife'
		'café':        'café'
		'Élan':        'Élans'
		'BlogPost':    'BlogPosts'
		'blog_post':   'blog_posts'
		'user_quiz':   'user_quizzes'
		'UserQuiz':    'UserQuizzes'
		'BlogFoot':    'BlogFeet'
		'user_canvas': 'user_canvases'
		'iPhone':      'iPhones'
		'CHILD':       'CHILDREN'
	}
	for word, many in plurals {
		assert plural(word) == many
		assert plural(many) == many, '${many} changed'
		assert singular(many) == word
		assert singular(word) == word, '${word} changed'
	}

	acronyms := {
		'APIs':    'API'
		'CPUs':    'CPU'
		'SKUs':    'SKU'
		'IDs':     'ID'
		'URLs':    'URL'
		'UserIDs': 'UserID'
		'APIs!':   'API!'
	}
	for many, one in acronyms {
		assert plural(many) == many
		assert singular(many) == one
	}

	// Words that end in "Is" and aren't acronyms change as words do.
	assert plural('Is') == 'Are'
	assert plural('UserIs') == 'UserAre'
	assert plural('AP Is') == 'AP Are'

	for one in ['house', 'bus', 'mouse', 'series', 'address'] {
		assert singular(plural(one)) == one
	}
}

fn test_plural_with_a_count() {
	assert plural('comment', 0) == 'comments'
	assert plural('comment', 1) == 'comment'
	assert plural('comment', 2) == 'comments'
	assert plural('comment', -1) == 'comment'
}

// These are the Rust port's tests.
fn test_the_rust_ports_plurals_and_singulars() {
	plurals := [['photo', 'photos'], ['photos', 'photos'], ['hero', 'heroes'],
		['quiz', 'quizzes'], ['wolf', 'wolves'], ['category', 'categories'], ['day', 'days'],
		['address', 'addresses'], ['box', 'boxes'], ['watch', 'watches'], ['dish', 'dishes'],
		['status', 'statuses'], ['analysis', 'analyses'], ['person', 'people'],
		['salesperson', 'salespeople'], ['child', 'children'], ['human', 'humans'],
		['leaf', 'leaves'], ['sheep', 'sheep'], ['blog-post', 'blog-posts'],
		['user_profile', 'user_profiles'], ['BlogPost', 'BlogPosts'], ['Child', 'Children'],
		['CHILD', 'CHILDREN'], ['VIDEO', 'VIDEOS'], ['iPhone', 'iPhones'], ['', '']]
	for pair in plurals {
		assert plural(pair[0]) == pair[1]
	}
	singulars := [['photos', 'photo'], ['photo', 'photo'], ['movies', 'movie'],
		['houses', 'house'], ['wolves', 'wolf'], ['user_categories', 'user_category'],
		['categories', 'category'], ['addresses', 'address'], ['boxes', 'box'],
		['watches', 'watch'], ['statuses', 'status'], ['status', 'status'],
		['analyses', 'analysis'], ['people', 'person'], ['salespeople', 'salesperson'],
		['blog-posts', 'blog-post'], ['sheep', 'sheep'], ['leaves', 'leaf'],
		['BlogPosts', 'BlogPost'], ['Children', 'Child'], ['USERS', 'USER']]
	for pair in singulars {
		assert singular(pair[0]) == pair[1]
	}
}
