module welcome

import laravel
import laravel.inertia
import laravel.web

pub fn show(mut r web.Request) web.Response {
	return inertia.render('Welcome', {
		'laravelVersion': inertia.Value(laravel.version)
	})
}
