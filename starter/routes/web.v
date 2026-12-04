module routes

import laravel.config
import laravel.routing
import laravel.web
import handlers.welcome

pub fn web_routes(mut route routing.Router, _ &config.Config) {
	route.get('/', welcome.show).named('home')

	route.set_fallback(fn (mut _ web.Request) web.Response {
		return web.abort(404)
	})
}
