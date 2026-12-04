// Module services holds the application's shared dependencies, built once
// at startup and read from any request or context with services.from(ctx).
module services

import context
import laravel
import laravel.config
import laravel.foundation

pub struct Services {}

pub fn new(_ &config.Env, _ &foundation.App) Services {
	return Services{}
}

pub fn from(ctx context.Context) &Services {
	return laravel.services_of[Services](ctx) or { panic('services: the context has no application') }
}
