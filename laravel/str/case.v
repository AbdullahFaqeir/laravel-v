module str

// kebab turns a name into kebab case: BlogPost becomes blog-post.
pub fn kebab(s string) string {
	return split(s).map(lower(it)).join('-')
}

// studly turns a name into studly (Pascal) case: blog_post becomes
// BlogPost.
pub fn studly(s string) string {
	return split(s).map(upper_first(lower(it))).join('')
}

// camel turns a name into camel case: blog_post becomes blogPost.
pub fn camel(s string) string {
	return lower_first(studly(s))
}

// lower_first makes a string's first letter small.
pub fn lower_first(s string) string {
	runes := s.runes()
	if runes.len == 0 {
		return s
	}
	mut out := [lower(runes[0].str()).runes()[0]]
	out << runes[1..]
	return out.string()
}
