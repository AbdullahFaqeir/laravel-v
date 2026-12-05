module auth

// views are the emails' views, which the application's views reach as
// laravel::auth.reset-password and laravel::auth.verify-email, by their
// paths. An application replaces one with its own file in
// resources/views/vendor/laravel/auth.
pub const views = {
	'auth/reset-password.html': $embed_file('views/reset-password.html').to_string()
	'auth/verify-email.html':   $embed_file('views/verify-email.html').to_string()
}

// pages are the routes whose URLs auth makes, with the parameters it
// fills: check_pages checks them when the application starts.
const pages = [
	Page{'password.reset', 'password reset links', '/reset-password/{token}', ['token']},
	Page{'verification.verify', 'verification links', '/verify-email/{id}/{hash}', ['id', 'hash']},
]

struct Page {
	name    string
	links   string
	example string
	params  []string
}

// check_pages returns a problem for each route that auth makes links to
// whose path lacks a parameter that the links fill, such as a
// password.reset route without {token}. lookup returns a route's path by
// its name.
pub fn check_pages(lookup fn (name string) ?string) []string {
	mut problems := []string{}
	for page in pages {
		pattern := lookup(page.name) or { continue }
		params := params_of(pattern)
		for param in page.params {
			if param !in params {
				problems << "auth: the route named ${page.name} is ${pattern}, so ${page.links} can't fill its {${param}} parameter: give it a path such as ${page.example}"
			}
		}
	}
	return problems
}

// params_of names a route path's parameters.
fn params_of(pattern string) []string {
	mut names := []string{}
	for segment in pattern.split('/') {
		if segment.starts_with('{') && segment.ends_with('}') {
			names << segment[1..segment.len - 1].trim_right('?').trim_string_right('...').all_before(':')
		}
	}
	return names
}
