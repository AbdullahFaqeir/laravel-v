module routing

fn uris(paths [][]Segment) []string {
	return paths.map(uri_of(it))
}

fn test_expand_plain_and_root() {
	paths, params := expand('/users/{user}/posts')!
	assert uris(paths) == ['/users/{user}/posts']
	assert params == ['user']
	root, none_ := expand('/')!
	assert uris(root) == ['/']
	assert none_ == []
}

fn test_expand_optional_parameters_make_one_path_per_form() {
	paths, params := expand('/archive/{year?}/{month?}')!
	assert uris(paths) == ['/archive/{year}/{month}', '/archive/{year}', '/archive']
	assert params == ['year', 'month']
	only, _ := expand('/{page?}')!
	assert uris(only) == ['/{page}', '/']
}

fn test_expand_wildcard_and_field() {
	paths, params := expand('/files/{path...}')!
	assert uris(paths) == ['/files/{path...}']
	assert params == ['path']
	blog, blog_params := expand('/blog/{post:slug}')!
	assert uris(blog) == ['/blog/{post}']
	assert blog_params == ['post']
}

fn expand_error(uri string) string {
	expand(uri) or { return err.msg() }
	return ''
}

fn test_expand_rejects_bad_paths() {
	assert expand_error('/a b') == "a route's path can't contain spaces"
	assert expand_error('/users//posts') == "a path can't have an empty segment"
	assert expand_error('/users/user-{id}').contains('mixes text and a parameter')
	assert expand_error('/a/{x?}/b') == 'only the last parameters of a path may be optional, and "b" follows one'
	assert expand_error('/a/{x...}/b') == '"{x...}" matches the rest of the path, so it must come last'
	assert expand_error('/a/{x}/{x}') == 'the parameter "x" appears twice'
	assert expand_error('/a/{1x}').contains("isn't a parameter")
	assert expand_error('/a/{x...:y}').contains("isn't a parameter")
}

fn segs(uri string) []Segment {
	paths, _ := expand(uri) or { panic(err) }
	return paths[0]
}

fn test_compare_paths_follows_servemux_rules() {
	assert compare_paths(segs('/users/create'), segs('/users/{user}')) == .more_specific
	assert compare_paths(segs('/users/{user}'), segs('/users/create')) == .more_general
	assert compare_paths(segs('/users/{a}'), segs('/users/{b}')) == .equivalent
	assert compare_paths(segs('/users/{a}'), segs('/posts/{a}')) == .disjoint
	assert compare_paths(segs('/users'), segs('/users/{a}')) == .disjoint
	// neither is more specific: both match /teams/all/new
	assert compare_paths(segs('/teams/{team}/new'), segs('/teams/all/{view}')) == .overlaps
	// a wildcard is more general than anything under it
	assert compare_paths(segs('/files/{path...}'), segs('/files/{id}')) == .more_general
	assert compare_paths(segs('/files/a/b/c'), segs('/files/{path...}')) == .more_specific
	assert compare_paths(segs('/files/{path...}'), segs('/files')) == .disjoint
	assert compare_paths(segs('/'), segs('/{path...}')) == .disjoint
	assert compare_paths(segs('/{a}/x/{rest...}'), segs('/y/{b}/z')) == .overlaps
}

fn test_compare_methods() {
	assert compare_methods('GET', 'GET') == .equivalent
	assert compare_methods('', 'GET') == .more_general
	assert compare_methods('POST', '') == .more_specific
	assert compare_methods('GET', 'HEAD') == .more_general
	assert compare_methods('GET', 'POST') == .disjoint
}

fn test_match_segments() {
	assert match_segments(segs('/users/{user}'), ['users', '7'])? == {
		'user': '7'
	}
	assert match_segments(segs('/files/{path...}'), ['files', 'a', 'b.pdf'])? == {
		'path': 'a/b.pdf'
	}
	if _ := match_segments(segs('/files/{path...}'), ['files']) {
		assert false, 'a wildcard needs at least one segment'
	}
	if _ := match_segments(segs('/users/{user}'), ['users', '']) {
		assert false, 'a parameter needs a non-empty segment'
	}
	assert match_segments(segs('/'), [])?.len == 0
}

fn test_constraints() {
	assert number('42') && !number('4x') && !number('')
	assert alpha('taylor') && !alpha('taylor1')
	assert alpha_numeric('abc123') && !alpha_numeric('abc-123')
	assert uuid('9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d') && !uuid('9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6')
	assert !uuid('9b1deb4d_3b7d-4bad-9bdd-2b0d7b3dcb6d')
	assert ulid('01ARZ3NDEKTSV4RRFFQ69G5FAV') && !ulid('81ARZ3NDEKTSV4RRFFQ69G5FAV') && !ulid('01ARZ3NDEKTSV4RRFFQ69G5FAU')
	category := in_list('movies', 'songs')
	assert category('songs') && !category('podcasts')
	slug := matches('[a-z0-9-]+')
	assert slug('hello-world-2') && !slug('Hello') && !slug('hello world') && !slug('')
}

fn test_fields_name_the_columns_that_find_models() {
	assert fields_of('/posts/{post:slug}/comments/{comment}') == {
		'post': 'slug'
	}
	assert fields_of('/users/{user}').len == 0
}
