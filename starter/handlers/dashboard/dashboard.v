module dashboard

import laravel.inertia
import laravel.web

// show renders the dashboard, which only users who verified their email
// address see.
pub fn show(mut r web.Request) web.Response {
	return inertia.render('Dashboard')
}
