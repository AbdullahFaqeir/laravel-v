// The application's Vite reads the public directory's build.
module laraveltest

import os
import laravel
import laravel.config
import laravel.routing
import laravel.vite
import laravel.web

fn test_the_application_finds_its_vite_build_in_the_public_directory() {
	root := os.join_path(os.temp_dir(), 'vite_app_${os.getpid()}')
	defer {
		os.rmdir_all(root) or {}
	}
	os.mkdir_all(os.join_path(root, 'public', 'build')) or { panic(err) }
	os.write_file(os.join_path(root, 'public', 'build', 'manifest.json'), '{"resources/js/app.tsx": {"file": "assets/app-1.js"}}') or {
		panic(err)
	}
	c := new(laravel.Options{
		root:   root
		routes: laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/tags', fn (mut r web.Request) web.Response {
					mut assets := vite.from(r)
					tags := assets.tags(r, 'resources/js/app.tsx') or { return web.fail(err) }
					return web.text(tags)
				})
			}
		}
	})
	c.get('/tags').assert_ok().assert_see('<script type="module" src="/build/assets/app-1.js"></script>')
}
