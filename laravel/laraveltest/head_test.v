// The head of pages, as the Go port's head_test.go checks it.
module laraveltest

import os
import laravel
import laravel.config
import laravel.head
import laravel.head.jsonld
import laravel.inertia
import context
import laravel.pagination
import laravel.routing
import laravel.web

struct HeadTitle {
	title string
}

// head_root writes the head tests' views under a new application root:
// a page and an error page that show the head alone.
fn head_root(name string) string {
	root := os.join_path(os.temp_dir(), 'head_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	for path, text in {
		'errors/4xx.html': '<head>{{ head() }}</head>'
		'page.html':       '<head>{{ head(title) }}</head><body>{{ title }}</body>'
		'app.html':        '<head>{{ inertia_head }}</head><body>{{ inertia }}</body>'
	} {
		full := os.join_path(root, 'resources', 'views', path)
		os.mkdir_all(os.dir(full)) or { panic(err) }
		os.write_file(full, text) or { panic(err) }
	}
	return root
}

fn head_client(name string, cfg head.Config, routes fn (mut route routing.Router, cfg &config.Config)) &Client {
	return new(laravel.Options{
		root:   head_root(name)
		env:    {
			'APP_NAME':  'Laravel'
			'APP_DEBUG': 'false'
			'APP_KEY':   'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
		}
		head:   cfg
		routes: laravel.Routes{
			web: routes
		}
	}, Setup{})
}

fn untitled() HeadTitle {
	return HeadTitle{}
}

fn test_a_pages_head_layers_its_defaults_routes_and_handler() {
	c := head_client('layers', head.Config{
		defaults: head.Head{
			description:  'Build something great.'
			canonical:    head.current_url('page')
			type:         'website'
			site_name:    'Laravel'
			twitter_card: 'summary_large_image'
		}
		errors:   fn (status int) head.Head {
			return head.Head{
				robots: 'noindex'
			}
		}
	}, fn (mut route routing.Router, _ &config.Config) {
		route.view('/about', 'page', untitled()).with_head(head.Head{
			title:       'About'
			description: 'Who we are.'
		})
		route.view('/contact', 'page', HeadTitle{'Contact'})
		route.get('/posts/{post}', fn (mut r web.Request) web.Response {
			head.merge(r, head.Head{
				title:  'Hello <World>'
				images: [
					head.Image{
						url:    '/images/hero.jpg'
						alt:    'Taylor\'s "sunrise"'
						width:  1200
						height: 630
					},
				]
				meta:   {
					'twitter:title': 'Hello'
				}
			})
			return web.view('page', untitled())
		})
		mut admin := route.prefix('/admin').with_head(head.Head{
			robots:         'noindex, nofollow'
			title_template: '%s · Admin'
			description:    'Group'
		})
		admin.get('/posts', fn (mut r web.Request) web.Response {
			head.merge(r, head.Head{ title: 'Posts' })
			head.merge(r, head.Head{ description: 'Handler' })
			return web.view('page', untitled())
		}).with_head(head.Head{ description: 'Route', title: 'Route' })
		route.get('/template', fn (mut r web.Request) web.Response {
			head.merge(r, head.Head{ title: 'Posts', title_template: 'Posts' })
			return web.view('page', untitled())
		})
	})

	c.get('/posts/1?utm_source=news&page=2').assert_ok()
		.assert_title('Hello <World> · Laravel')
		.assert_meta('description', 'Build something great.')
		.assert_link('canonical', 'http://localhost/posts/1?page=2')
		.assert_meta('og:type', 'website')
		.assert_meta('og:site_name', 'Laravel')
		.assert_meta('og:title', 'Hello <World> · Laravel')
		.assert_meta('og:description', 'Build something great.')
		.assert_meta('og:image', 'http://localhost/images/hero.jpg')
		.assert_meta('og:image:alt', 'Taylor\'s "sunrise"')
		.assert_meta('og:image:width', '1200')
		.assert_meta('twitter:card', 'summary_large_image')
		.assert_meta('twitter:title', 'Hello')
		.assert_meta('twitter:description', 'Build something great.')
		.assert_meta('twitter:image', 'http://localhost/images/hero.jpg')
		.assert_meta_missing('robots')
		.assert_see('<meta property="og:title" content="Hello &lt;World&gt; · Laravel">')
		.assert_see('<meta property="og:image:alt" content="Taylor&#039;s &quot;sunrise&quot;">')

	// A route's metadata, and a title the layout gives the head.
	c.get('/about').assert_title('About · Laravel').assert_meta('description', 'Who we are.')
	c.get('/contact').assert_title('Contact · Laravel').assert_meta('description', 'Build something great.')

	// The handler wins over the route, which wins over its group.
	c.get('/admin/posts').assert_title('Posts · Admin').assert_meta('description', 'Handler').assert_meta('robots',
		'noindex, nofollow')

	// An error page takes its title from the status and its metadata from
	// the errors' head, without a canonical link.
	c.get('/nothing-here').assert_not_found().assert_title('Not Found · Laravel').assert_meta('robots',
		'noindex').assert_dont_see('rel="canonical"')

	// A title template without %s fails the render.
	c.get('/template').assert_status(500)
}

struct JobPosting {
	title    string
	location string @[json: 'jobLocation'; omitempty]
}

fn (JobPosting) schema_type() string {
	return 'JobPosting'
}

fn schema_client(name string, schemas []head.Schema) &Client {
	return head_client(name, head.Config{
		defaults: head.Head{
			schemas: [head.schema(jsonld.WebSite{ name: 'Laravel', url: 'https://example.com' })]
		}
	}, fn [schemas] (mut route routing.Router, _ &config.Config) {
		route.get('/page', fn [schemas] (mut r web.Request) web.Response {
			head.merge(r, head.Head{ schemas: schemas })
			return web.view('page', untitled())
		})
	})
}

fn test_schemas_render_as_json_ld() {
	res := schema_client('schemas', [
		head.schema(jsonld.Product{
			name:   'Shoes </script>'
			brand:  jsonld.Brand{
				name: 'Acme'
			}
			offers: jsonld.Offer{
				price:        '49.99'
				currency:     'USD'
				availability: jsonld.in_stock
			}
		}),
		head.schema(jsonld.Breadcrumbs([
			jsonld.Breadcrumb{'Home', 'https://example.com'},
			jsonld.Breadcrumb{'Shop', 'https://example.com/shop'},
		])),
		head.schema(jsonld.thing({
			'@type':       'Recipe'
			'name':        'Pancakes'
			'recipeYield': 4
		})),
		head.schema(JobPosting{
			title: 'Go developer'
		}),
		// The same schema twice renders once.
		head.schema(JobPosting{
			title: 'Go developer'
		}),
	]).get('/page').assert_ok()

	res.assert_see('<script type="application/ld+json">{"@context":"https://schema.org","@type":"WebSite","name":"Laravel","url":"https://example.com"}</script>')
		.assert_see('{"@context":"https://schema.org","@type":"Product","brand":{"@type":"Brand","name":"Acme"},"name":"Shoes \\u003c/script\\u003e","offers":{"@type":"Offer","availability":"https://schema.org/InStock","price":"49.99","priceCurrency":"USD"}}')
		.assert_see('{"@context":"https://schema.org","@type":"BreadcrumbList","itemListElement":[{"@type":"ListItem","position":1,"name":"Home","item":"https://example.com"},{"@type":"ListItem","position":2,"name":"Shop","item":"https://example.com/shop"}]}')
		.assert_see('{"@context":"https://schema.org","@type":"Recipe","name":"Pancakes","recipeYield":4}')
		.assert_dont_see('Shoes </script>')
		.assert_schema('Product')
		.assert_schema('JobPosting')
	assert res.body().count('"@type":"JobPosting"') == 1

	// An empty value, or an empty type, fails the render.
	for i, s in [
		head.schema(jsonld.thing({
			'@type':       'Recipe'
			'ingredients': ['eggs', '']
		})),
		head.schema(jsonld.thing({
			'name': 'Untyped'
		})),
	] {
		schema_client('bad_schema_${i}', [s]).get('/page').assert_status(500)
	}
}

fn test_paginated_head_sets_canonical_and_neighbor_links() {
	c := head_client('paginated', head.Config{
		defaults: head.Head{
			canonical: head.current_url()
		}
	}, fn (mut route routing.Router, _ &config.Config) {
		route.get('/posts', fn (mut r web.Request) web.Response {
			posts := pagination.new(['a', 'b'], 6, r.page(2))
			head.merge(r, head.paginated(posts))
			return web.view('page', untitled())
		})
		route.get('/articles', fn (mut r web.Request) web.Response {
			articles := pagination.simple(['a', 'b', 'c'], r.page_named('p', 2))
			head.merge(r, head.paginated(articles))
			return web.view('page', untitled())
		})
		route.get('/feed', fn (mut r web.Request) web.Response {
			prev := pagination.Cursor{
				values: {
					'id': pagination.CursorValue(i64(10))
				}
				before: true
			}
			next := pagination.Cursor{
				values: {
					'id': pagination.CursorValue(i64(20))
				}
			}
			items := pagination.new_cursor(['a', 'b'], r.page(2), prev, next)
			head.merge(r, head.paginated(items))
			return web.view('page', untitled())
		})
	})

	// The first page has a next page and no previous one.
	c.get('/posts?page=1&utm_source=news').assert_ok()
		.assert_link('canonical', 'http://localhost/posts?page=1')
		.assert_link_missing('prev')
		.assert_link('next', 'http://localhost/posts?page=2')
	// A middle page has both.
	c.get('/posts?page=2&utm_source=news').assert_ok()
		.assert_link('canonical', 'http://localhost/posts?page=2')
		.assert_link('prev', 'http://localhost/posts?page=1')
		.assert_link('next', 'http://localhost/posts?page=3')
	// The last page has a previous page and no next one.
	c.get('/posts?page=3').assert_ok()
		.assert_link('canonical', 'http://localhost/posts?page=3')
		.assert_link('prev', 'http://localhost/posts?page=2')
		.assert_link_missing('next')
	// A page name of its own stays in the canonical link and the links.
	c.get('/articles?p=2&utm_source=news').assert_ok()
		.assert_link('canonical', 'http://localhost/articles?p=2')
		.assert_link('prev', 'http://localhost/articles?p=1')
		.assert_link('next', 'http://localhost/articles?p=3')
	// A cursor paginator keeps the cursor parameter.
	next_cursor := pagination.Cursor{
		values: {
			'id': pagination.CursorValue(i64(20))
		}
	}.str()
	prev_cursor := pagination.Cursor{
		values: {
			'id': pagination.CursorValue(i64(10))
		}
		before: true
	}.str()
	c.get('/feed?cursor=${next_cursor}&utm_source=news').assert_ok()
		.assert_link('canonical', 'http://localhost/feed?cursor=${next_cursor}')
		.assert_link('prev', 'http://localhost/feed?cursor=${prev_cursor}')
		.assert_link('next', 'http://localhost/feed?cursor=${next_cursor}')
}

fn test_head_icons_theme_colors_hints_and_feeds() {
	c := head_client('icons', head.Config{
		defaults: head.Head{
			theme_colors: [head.ThemeColor{
				color: '#ffffff'
			}, head.ThemeColor{
				color: '#111827'
				media: head.dark
			}]
			icons:        [
				head.Icon{
					href: '/favicon.svg'
					type: 'image/svg+xml'
				},
				head.Icon{
					href:  '/favicon-32.png'
					type:  'image/png'
					sizes: '32x32'
				},
				head.Icon{
					href:  '/favicon-dark.svg'
					type:  'image/svg+xml'
					media: head.dark
				},
				head.apple_touch_icon('/apple-touch-icon.png', '180x180'),
			]
			manifest:     '/site.webmanifest'
			preconnect:   ['https://fonts.bunny.net']
			preloads:     [head.Preload{
				href: '/fonts/inter.woff2'
				as:   'font'
				type: 'font/woff2'
			}, head.Preload{
				href: '/css/critical.css'
				as:   'style'
			}]
			feeds:        [head.atom('/feed.atom', 'Acme Blog')]
		}
	}, fn (mut route routing.Router, _ &config.Config) {
		route.get('/', fn (mut r web.Request) web.Response {
			tags := head.tags(r) or { return web.fail(err) }
			return web.text(tags.join('\n'))
		})
		route.view('/home', 'page', untitled())
		route.get('/blog', fn (mut r web.Request) web.Response {
			head.merge(r, head.Head{
				title:        'Blog'
				// Replaces the default theme color without a media, and
				// keeps the dark one.
				theme_colors: [head.ThemeColor{
					color: '#f8fafc'
				}]
				manifest:     '/blog.webmanifest'
				preconnect:   ['https://fonts.bunny.net', 'https://cdn.acme.test']
				preloads:     [
					head.Preload{
						href:         '/fonts/mono.woff2'
						as:           'font'
						type:         'font/woff2'
						cross_origin: 'anonymous'
					},
				]
				feeds:        [head.atom('/feed.atom', 'Acme Engineering'),
					head.rss('/blog/rss.xml', 'Engineering RSS')]
				links:        [
					head.Link{
						rel:   'search'
						href:  '/opensearch.xml'
						type:  'application/opensearchdescription+xml'
						title: 'Search Acme'
					},
					head.Link{
						rel:   'search'
						href:  '/blog-search.xml'
						type:  'application/opensearchdescription+xml'
						title: 'Search Blog'
					},
				]
			})
			return web.view('page', untitled())
		})
	})

	c.get('/home').assert_ok()
		.assert_see('<meta name="theme-color" content="#ffffff">')
		.assert_see('<meta name="theme-color" content="#111827" media="(prefers-color-scheme: dark)">')
		.assert_see('<link rel="icon" href="/favicon.svg" type="image/svg+xml">')
		.assert_see('<link rel="icon" href="/favicon-32.png" type="image/png" sizes="32x32">')
		.assert_see('<link rel="icon" href="/favicon-dark.svg" type="image/svg+xml" media="(prefers-color-scheme: dark)">')
		.assert_see('<link rel="apple-touch-icon" href="/apple-touch-icon.png" sizes="180x180">')
		.assert_see('<link rel="manifest" href="/site.webmanifest">')
		.assert_see('<link rel="preconnect" href="https://fonts.bunny.net">')
		.assert_see('<link rel="preload" href="/fonts/inter.woff2" as="font" type="font/woff2" crossorigin>')
		.assert_see('<link rel="preload" href="/css/critical.css" as="style">')
		.assert_see('<link rel="alternate" type="application/atom+xml" title="Acme Blog" href="/feed.atom">')

	// Inertia's tags carry their keys.
	tags := c.get('/').assert_ok().body()
	for want in [
		'<meta data-inertia="theme-color" name="theme-color" content="#ffffff">',
		'<meta data-inertia="theme-color:(prefers-color-scheme: dark)" name="theme-color" content="#111827" media="(prefers-color-scheme: dark)">',
		'<link data-inertia="manifest" rel="manifest" href="/site.webmanifest">',
		'<link data-inertia="preconnect:https://fonts.bunny.net" rel="preconnect" href="https://fonts.bunny.net">',
		'<link data-inertia="preload:font:/fonts/inter.woff2" rel="preload" href="/fonts/inter.woff2" as="font" type="font/woff2" crossorigin>',
		'<link data-inertia="feed:application/atom+xml:/feed.atom" rel="alternate" type="application/atom+xml" title="Acme Blog" href="/feed.atom">',
	] {
		assert tags.contains(want), 'the tags miss ${want}:\n${tags}'
	}

	res := c.get('/blog').assert_ok()
		.assert_see('<meta name="theme-color" content="#f8fafc">')
		.assert_dont_see('content="#ffffff"')
		.assert_see('<meta name="theme-color" content="#111827" media="(prefers-color-scheme: dark)">')
		.assert_see('<link rel="manifest" href="/blog.webmanifest">')
		.assert_dont_see('href="/site.webmanifest"')
		.assert_see('<link rel="preconnect" href="https://fonts.bunny.net">')
		.assert_see('<link rel="preconnect" href="https://cdn.acme.test">')
		.assert_see('<link rel="preload" href="/fonts/mono.woff2" as="font" type="font/woff2" crossorigin="anonymous">')
		.assert_see('<link rel="alternate" type="application/atom+xml" title="Acme Engineering" href="/feed.atom">')
		.assert_dont_see('title="Acme Blog"')
		.assert_see('<link rel="alternate" type="application/rss+xml" title="Engineering RSS" href="/blog/rss.xml">')
		.assert_see('<link rel="search" href="http://localhost/opensearch.xml" type="application/opensearchdescription+xml" title="Search Acme">')
		.assert_see('<link rel="search" href="http://localhost/blog-search.xml" type="application/opensearchdescription+xml" title="Search Blog">')
	assert res.body().count('href="https://fonts.bunny.net"') == 1
}

fn test_inertia_pages_carry_their_head() {
	c := new(laravel.Options{
		root:       head_root('inertia')
		env:        {
			'APP_NAME':  'Laravel'
			'APP_DEBUG': 'false'
			'APP_KEY':   'base64:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE='
		}
		head:       head.Config{
			defaults: head.Head{
				description: 'Build something great.'
				type:        'website'
			}
		}
		middleware: fn (mut m laravel.Middleware, _ &config.Config) {
			m.web << inertia.Middleware{
				version: fn (_ &web.Request) string {
					return 'v1'
				}
			}
		}
		routes:     laravel.Routes{
			web: fn (mut route routing.Router, _ &config.Config) {
				route.get('/dashboard', fn (mut r web.Request) web.Response {
					head.merge(r, head.Head{ title: 'Dashboard' })
					return inertia.render('Dashboard', inertia.props({
						'stats': inertia.optional(fn (_ context.Context) !int {
							return 7
						})
					}))
				})
				route.get('/clash', fn (mut r web.Request) web.Response {
					return inertia.render('Dashboard', inertia.props({
						'head': 'mine'
					}))
				})
			}
		}
	}, Setup{})

	page := c.get('/dashboard').assert_ok().assert_inertia('Dashboard').assert_title('Dashboard · Laravel').assert_see('<head><title data-inertia="title">Dashboard · Laravel</title>')

	c.with_header('X-Inertia', 'true').with_header('X-Inertia-Version', 'v1').get('/dashboard').assert_title('Dashboard · Laravel').assert_meta('og:title',
		'Dashboard · Laravel')

	// A partial reload leaves the head out, and the client keeps the last.
	page.reload_only('stats').assert_prop('stats', 7).assert_prop_missing('head')

	// A page prop can't replace the head.
	c.get('/clash').assert_status(500)
}
