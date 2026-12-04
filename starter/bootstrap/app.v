module bootstrap

import laravel
import laravel.config
import laravel.console
import commands
import routes
import services

// options describes the application: its routes, middleware, commands and
// services. main.v runs it, and tests build it the same way.
pub fn options() laravel.Options {
	return laravel.Options{
		routes:     laravel.Routes{
			web:    routes.web_routes
			api:    routes.api_routes
			health: '/up'
		}
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			// m.web << my_middleware
		}
		commands:   [console.Command(commands.Inspire{})]
		services:   laravel.build_services(services.new)
	}
}
