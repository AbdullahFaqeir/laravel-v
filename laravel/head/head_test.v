module head

import context
import laravel.head.jsonld

struct JobPosting {
	title    string
	location string @[json: 'jobLocation'; omitempty]
}

fn (JobPosting) schema_type() string {
	return 'JobPosting'
}

fn page_ctx(cfg Config, target string) context.Context {
	return new_context(context.background(), cfg, Page{
		name:  'Laravel'
		root:  'http://example.com'
		path:  target.all_before('?')
		query: if target.contains('?') { target.all_after('?') } else { '' }
	})
}

fn test_layers_render_in_order() {
	cfg := Config{
		defaults: Head{
			description:  'Build something great.'
			canonical:    current_url('page')
			type:         'website'
			site_name:    'Laravel'
			twitter_card: 'summary_large_image'
		}
		errors:   fn (status int) Head {
			return Head{
				robots: 'noindex'
			}
		}
	}
	ctx := page_ctx(cfg, '/posts/1?utm_source=news&page=2')
	merge(ctx, Head{
		title:  'Hello <World>'
		images: [Image{
			url:    '/images/hero.jpg'
			alt:    'Taylor\'s "sunrise"'
			width:  1200
			height: 630
		}]
		meta:   {
			'twitter:title': 'Hello'
		}
	})
	got := render(ctx)!
	assert got == [
		'<title>Hello &lt;World&gt; · Laravel</title>',
		'<meta name="description" content="Build something great.">',
		'<link rel="canonical" href="http://example.com/posts/1?page=2">',
		'<meta property="og:type" content="website">',
		'<meta property="og:site_name" content="Laravel">',
		'<meta property="og:title" content="Hello &lt;World&gt; · Laravel">',
		'<meta property="og:description" content="Build something great.">',
		'<meta property="og:image" content="http://example.com/images/hero.jpg">',
		'<meta property="og:image:alt" content="Taylor&#039;s &quot;sunrise&quot;">',
		'<meta property="og:image:width" content="1200">',
		'<meta property="og:image:height" content="630">',
		'<meta name="twitter:card" content="summary_large_image">',
		'<meta name="twitter:title" content="Hello">',
		'<meta name="twitter:description" content="Build something great.">',
		'<meta name="twitter:image" content="http://example.com/images/hero.jpg">',
		'<meta name="twitter:image:alt" content="Taylor&#039;s &quot;sunrise&quot;">',
	].join('\n')

	keyed := tags(ctx)!
	assert keyed[0] == '<title data-inertia="title">Hello &lt;World&gt; · Laravel</title>'
	assert keyed[2] == '<link data-inertia="canonical" rel="canonical" href="http://example.com/posts/1?page=2">'

	error_page(ctx, 404)
	failed := render(ctx)!
	assert failed.starts_with('<title>Not Found · Laravel</title>\n<meta name="description" content="Build something great.">\n<meta name="robots" content="noindex">')
	assert !failed.contains('canonical')

	plain := page_ctx(Config{}, '/')
	assert render(plain)! == '<title>Laravel</title>'
	merge(plain, Head{ title: 'Posts', title_template: 'Posts' })
	if _ := render(plain) {
		assert false, 'a template without %s rendered'
	} else {
		assert err.msg() == 'head: the title template "Posts" must hold %s once'
	}
	assert render(page_ctx(Config{}, '/'), Head{ title: 'Contact' })! == '<title>Contact · Laravel</title>'
}

fn test_schemas_render_as_json_ld() {
	ctx := page_ctx(Config{
		defaults: Head{
			schemas: [schema(jsonld.WebSite{ name: 'Laravel', url: 'https://example.com' })]
		}
	}, '/page')
	merge(ctx, Head{
		schemas: [
			schema(jsonld.Product{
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
			schema(jsonld.Breadcrumbs([
				jsonld.Breadcrumb{'Home', 'https://example.com'},
				jsonld.Breadcrumb{'Shop', 'https://example.com/shop'},
			])),
			schema(jsonld.thing({
				'@type':       'Recipe'
				'name':        'Pancakes'
				'recipeYield': 4
			})),
			schema(JobPosting{
				title: 'Go developer'
			}),
			schema(JobPosting{
				title: 'Go developer'
			}),
		]
	})
	got := render(ctx)!
	assert got.contains('<script type="application/ld+json">{"@context":"https://schema.org","@type":"WebSite","name":"Laravel","url":"https://example.com"}</script>')
	assert got.contains('{"@context":"https://schema.org","@type":"Product","brand":{"@type":"Brand","name":"Acme"},"name":"Shoes \\u003c/script\\u003e","offers":{"@type":"Offer","availability":"https://schema.org/InStock","price":"49.99","priceCurrency":"USD"}}')
	assert got.contains('{"@context":"https://schema.org","@type":"BreadcrumbList","itemListElement":[{"@type":"ListItem","position":1,"name":"Home","item":"https://example.com"},{"@type":"ListItem","position":2,"name":"Shop","item":"https://example.com/shop"}]}')
	assert got.contains('{"@context":"https://schema.org","@type":"Recipe","name":"Pancakes","recipeYield":4}')
	assert got.count('"@type":"JobPosting"') == 1
	assert !got.contains('Shoes </script>')

	for s in [
		schema(jsonld.thing({
			'@type':       'Recipe'
			'ingredients': ['eggs', '']
		})),
		schema(jsonld.thing({
			'name': 'Untyped'
		})),
	] {
		bad := page_ctx(Config{}, '/')
		merge(bad, Head{ schemas: [s] })
		if _ := render(bad) {
			assert false, 'an empty value rendered'
		}
	}
	bad := page_ctx(Config{}, '/')
	merge(bad, Head{
		schemas: [schema(jsonld.thing({
			'@type':       'Recipe'
			'ingredients': ['eggs', '']
		}))]
	})
	render(bad) or {
		assert err.msg() == 'head: the Recipe schema has an empty string at ingredients[1]: leave the field out instead'
	}
}

fn test_icons_theme_colors_hints_and_feeds_merge() {
	cfg := Config{
		defaults: Head{
			theme_colors: [ThemeColor{
				color: '#ffffff'
			}, ThemeColor{
				color: '#111827'
				media: dark
			}]
			icons:        [
				Icon{
					href: '/favicon.svg'
					type: 'image/svg+xml'
				},
				Icon{
					href:  '/favicon-32.png'
					type:  'image/png'
					sizes: '32x32'
				},
				apple_touch_icon('/apple-touch-icon.png', '180x180'),
			]
			manifest:     '/site.webmanifest'
			preconnect:   ['https://fonts.bunny.net']
			preloads:     [Preload{
				href: '/fonts/inter.woff2'
				as:   'font'
				type: 'font/woff2'
			}, Preload{
				href: '/css/critical.css'
				as:   'style'
			}]
			feeds:        [atom('/feed.atom', 'Acme Blog')]
		}
	}
	ctx := page_ctx(cfg, '/blog')
	merge(ctx, Head{
		title:        'Blog'
		theme_colors: [ThemeColor{
			color: '#f8fafc'
		}]
		manifest:     '/blog.webmanifest'
		preconnect:   ['https://fonts.bunny.net', 'https://cdn.acme.test']
		feeds:        [atom('/feed.atom', 'Acme Engineering'), rss('/feed.rss', 'RSS')]
	})
	got := render(ctx)!
	assert got == [
		'<title>Blog · Laravel</title>',
		'<meta name="theme-color" content="#f8fafc">',
		'<meta name="theme-color" content="#111827" media="(prefers-color-scheme: dark)">',
		'<link rel="icon" href="/favicon.svg" type="image/svg+xml">',
		'<link rel="icon" href="/favicon-32.png" type="image/png" sizes="32x32">',
		'<link rel="apple-touch-icon" href="/apple-touch-icon.png" sizes="180x180">',
		'<link rel="manifest" href="/blog.webmanifest">',
		'<link rel="preconnect" href="https://fonts.bunny.net">',
		'<link rel="preconnect" href="https://cdn.acme.test">',
		'<link rel="preload" href="/fonts/inter.woff2" as="font" type="font/woff2" crossorigin>',
		'<link rel="preload" href="/css/critical.css" as="style">',
		'<link rel="alternate" type="application/atom+xml" title="Acme Engineering" href="/feed.atom">',
		'<link rel="alternate" type="application/rss+xml" title="RSS" href="/feed.rss">',
	].join('\n')
}
