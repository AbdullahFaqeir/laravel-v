module bootstrap

import laravel
import laravel.auth
import laravel.config
import laravel.db.sqlite
import laravel.inertia
import laravel.middleware
import laravel.session
import laravel.web
import commands
import jobs
import database.migrations
import database.schema
import database.seeders
import listeners
import models
import resources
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
			// The settings page's appearance cookie is read by the page's
			// own script, so it stays unencrypted.
			m.replace(middleware.EncryptCookies{
				except: ['appearance']
			})
			m.web << HandleAppearance{}
			m.web << auth.Session[models.User]{}

			m.web << inertia.Middleware{
				share:      shared_props
				error_page: 'Error'
			}
		}
		views:      resources.views
		drivers:    [sqlite.driver]
		migrations: migrations.all
		schema:     schema.dumps
		seeders:    seeders.all
		listeners:  listeners.all()
		commands:   commands.all()
		jobs:       jobs.all()
		schedule:   commands.scheduled
		services:   laravel.build_services(services.new)
	}
}

// shared_props returns the props every Inertia page receives: the application's
// name, the logged-in user, and a status the previous request flashed.
fn shared_props(mut r web.Request) !inertia.Props {
	mut user := inertia.nothing
	if u := auth.user[models.User](r) {
		user = inertia.Value(inertia.props({
			'id':                inertia.Value(u.id)
			'name':              inertia.Value(u.name)
			'email':             inertia.Value(u.email)
			'email_verified_at': if verified := u.email_verified_at {
				inertia.Value(verified.format_rfc3339())
			} else {
				inertia.nothing
			}
		}))
	}
	mut status := inertia.nothing
	if r.has_session() {
		mut s := r.session()
		if flashed := session.value[string](mut s, 'status') {
			status = inertia.Value(flashed)
		}
	}
	return inertia.props({
		'name':   inertia.Value(config.from(r).app.name)
		'auth':   inertia.Value(inertia.props({
			'user': user
		}))
		'status': status
	})
}
