module bootstrap

import laravel
import laravel.config
import laravel.console
import laravel.db.sqlite
import commands
import database.migrations
import database.schema
import database.seeders
import listeners
import routes
import services

// options describes the application: its routes, middleware, database,
// commands and services. main.v runs it, and tests build it the same way.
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
		drivers:    [sqlite.driver]
		migrations: migrations.all
		schema:     schema.dumps
		seeders:    seeders.all
		listeners:  listeners.all()
		commands:   [console.Command(commands.Inspire{})]
		services:   laravel.build_services(services.new)
	}
}
