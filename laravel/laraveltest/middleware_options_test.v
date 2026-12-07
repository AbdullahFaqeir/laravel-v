// The Go port's TestMiddlewareOptionChangesTheDefaults: the middleware
// option adds to each group, and replace and remove change the defaults
// whichever group they're in.
module laraveltest

import laravel
import laravel.config
import laravel.middleware
import laravel.routing
import laravel.web

@[heap]
struct SavedName {
mut:
	name string
}

struct RanTag {
	name string
}

fn (t RanTag) handle(mut r web.Request, next web.Next) web.Response {
	res := next(mut r)
	ran := res.header.get_custom('X-Ran') or { '' }
	return res.with_header('X-Ran', if ran == '' { t.name } else { ran + ',' + t.name })
}

fn test_the_middleware_option_changes_the_defaults() {
	mut saved := &SavedName{}
	client := new(laravel.Options{
		root:       '/nonexistent-laravel-root'
		routes:     laravel.Routes{
			web: fn [mut saved] (mut route routing.Router, _ &config.Config) {
				route.post('/name', fn [mut saved] (mut r web.Request) web.Response {
					saved.name = r.input('name')
					return web.no_content()
				})
				route.get('/name', fn [mut saved] (mut r web.Request) web.Response {
					return web.text('name: ${saved.name}')
				})
			}
			api: fn (mut route routing.Router, _ &config.Config) {
				route.get('/name', fn (mut r web.Request) web.Response {
					return web.text('api')
				})
			}
		}
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.global << RanTag{'global'}
			m.web << RanTag{'web'}
			m.api << RanTag{'api'}
			m.remove(middleware.ValidateCSRFToken{})
			m.replace(middleware.TrimStrings{
				except: ['name']
			})
		}
	}, Setup{}).with_header('Sec-Fetch-Site', 'cross-site')

	client.post('/name', {
		'name': ' Taylor '
	}).assert_no_content()
	res := client.get('/name').assert_ok().assert_see('name:  Taylor ')
	assert (res.res.header.get_custom('X-Ran') or { '' }) == 'web,global'
	api := client.get('/api/name').assert_ok()
	assert (api.res.header.get_custom('X-Ran') or { '' }) == 'api,global'
}
