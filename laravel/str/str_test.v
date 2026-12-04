module str

fn test_snake() {
	assert snake('BlogPost') == 'blog_post'
	assert snake('blogPost') == 'blog_post'
	assert snake('User') == 'user'
	assert snake('HTTPServer') == 'http_server'
	assert snake('user_id') == 'user_id'
	assert snake('Api2Client') == 'api2_client'
}

fn test_plural_and_singular() {
	pairs := {
		'post':     'posts'
		'category': 'categories'
		'box':      'boxes'
		'church':   'churches'
		'bus':      'buses'
		'day':      'days'
		'person':   'people'
		'child':    'children'
		'leaf':     'leaves'
		'knife':    'knives'
		'news':     'news'
		'user':     'users'
	}
	for one, many in pairs {
		assert plural(one) == many
	}
	for one, many in pairs {
		if one !in ['knife'] {
			assert singular(many) == one
		}
	}
	assert plural('Person') == 'People'
}
