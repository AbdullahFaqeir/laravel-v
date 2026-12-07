// The Go port's App.BasePath: APP_BASE_PATH, relative to the directory that
// holds .env, is where public, storage and the rest resolve.
module laravel

import os
import laravel.config

fn test_paths_resolve_against_the_base_path() {
	root := os.join_path(os.temp_dir(), 'laravel_paths_${os.getpid()}')
	os.mkdir_all(os.join_path(root, 'app', 'public'))!
	defer {
		os.rmdir_all(root) or {}
	}
	mut a := new(Options{
		root: root
		env:  {
			'APP_BASE_PATH': 'app'
		}
	})!
	app := a.app.config.app
	assert app.base_path == os.join_path(os.real_path(root), 'app')
	assert app.public_path('images', 'logo.svg') == os.join_path(app.base_path, 'public', 'images', 'logo.svg')
	assert app.storage_path() == os.join_path(app.base_path, 'storage')
	assert app.storage_path('app', 'invoices', '1234.pdf') == os.join_path(app.base_path, 'storage', 'app', 'invoices', '1234.pdf')

	mut b := new(Options{
		root: root
	})!
	assert b.app.config.app.base_path == os.real_path(root)

	mut c := new(Options{
		root:      root
		env:       {
			'APP_BASE_PATH': '/srv/www'
		}
		configure: fn (mut cfg config.Config, mut _ config.Env) {
			assert cfg.app.base_path == '/srv/www'
		}
	})!
	assert c.app.config.app.base_path == '/srv/www'
}
