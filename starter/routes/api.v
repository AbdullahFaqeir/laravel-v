module routes

import laravel
import laravel.config
import laravel.routing
import laravel.web

pub fn api_routes(mut route routing.Router, _ &config.Config) {
	route.get('/version', version)

	route.fallback(fn (mut _ web.Request) web.Response {
		return web.abort(404)
	})
}

fn version(mut _ web.Request) web.Response {
	return web.json({
		'laravel': laravel.version
	})
}
