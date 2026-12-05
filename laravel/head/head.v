// Module head manages the tags rendered inside a page's <head> element:
// the title, meta description, canonical link, robots directives, Open
// Graph tags, Twitter cards and JSON-LD structured data. Since crawlers
// read only the first HTML response, Laravel renders these tags on the
// server for both views and Inertia pages.
//
// Each page's head is built in layers. The application's Config sets the
// defaults, routes and route groups add their own (with_head), and
// handlers call merge for what depends on the request:
//
//	pub fn show(mut r web.Request) web.Response {
//		post := model.from_route[models.Post](mut r, 'post') or { return web.fail(err) }
//		head.merge(r, head.Head{title: post.title, description: post.excerpt})
//		return web.view('posts.show', post)
//	}
//
// Layouts render the tags with the head() template helper, and Inertia
// root views receive them as inertia_head. Call render or tags directly
// when building a response of your own.
module head

import context
import sync
import laravel.jinja
import laravel.jsontext

// Head holds a page's <head> metadata at any layer: the application's
// defaults, a route's or group's, a handler's, or an error page's. A field
// left at its zero value keeps the value of the layers below.
pub struct Head {
pub:
	// title is the page's <title>, formatted with title_template, such as
	// "About · Laravel", except in Config.defaults, where it renders as it
	// is and replaces the application's name on pages that set no title.
	title string
	// title_template formats the titles that aren't defaults, where %s
	// stands for the title, such as "%s | Laravel News". It must hold %s
	// once. The highest layer with one wins; the default is "%s · "
	// followed by the application's name. "%s" renders titles alone.
	title_template string
	// description sets <meta name="description">. The Open Graph and
	// Twitter descriptions fall back to it.
	description string
	// canonical sets the page's canonical <link>, made with current_url or
	// canonical_url.
	canonical ?Canonical
	// robots sets <meta name="robots">, such as "noindex, nofollow".
	robots string
	// type sets og:type, such as "website" or "article".
	type string
	// site_name sets og:site_name.
	site_name string
	// images sets the Open Graph images. Images replace those of the layers
	// below, and Twitter falls back to the first.
	images []Image
	// twitter_card sets twitter:card, such as "summary" or
	// "summary_large_image". The Twitter title, description and image fall
	// back to the Open Graph ones.
	twitter_card string
	// theme_colors sets <meta name="theme-color"> tags, each optionally
	// for a media query such as head.light or head.dark. An entry for the
	// same media replaces the one below.
	theme_colors []ThemeColor
	// icons sets the favicon and touch icon <link> tags. They join those of
	// the layers below, replacing an entry with the same rel, href, sizes
	// and media.
	icons []Icon
	// manifest sets <link rel="manifest" href="...">, such as
	// "/site.webmanifest".
	manifest string
	// preconnect lists origins to warm up with <link rel="preconnect">,
	// such as "https://fonts.bunny.net". Higher layers add the ones that
	// are new.
	preconnect []string
	// preloads lists resources for <link rel="preload">. They join those of
	// the layers below, one per href and as.
	preloads []Preload
	// feeds lists the RSS or Atom <link rel="alternate"> feeds, made with
	// rss or atom. They join those of the layers below, replacing an entry
	// with the same href and type.
	feeds []Feed
	// meta holds more <meta> tags by name, such as "og:locale",
	// "article:author" or "twitter:site". Open Graph names render with a
	// property attribute, the rest with a name attribute. An entry wins
	// over the tag a field above makes with the same name.
	meta map[string]string
	// links holds more <link> tags, such as alternate languages,
	// pagination or OpenSearch. A higher layer's link with the same
	// identity replaces the one below.
	links []Link
	// schemas holds JSON-LD structured data, each rendered as a <script
	// type="application/ld+json">, made with schema. They join those of
	// the layers below, and identical documents render once.
	schemas []Schema
}

// The common media queries, for ThemeColor, Icon and Link.
pub const light = '(prefers-color-scheme: light)'
pub const dark = '(prefers-color-scheme: dark)'

// ThemeColor is a <meta name="theme-color"> tag, optionally for a media
// query such as head.dark.
pub struct ThemeColor {
pub:
	color string // the CSS color, such as "#111827"
	media string
}

// Icon is a favicon or touch icon <link> tag. Its href renders as it is.
pub struct Icon {
pub:
	href  string // the icon's path or URL, such as "/favicon.svg"
	rel   string // "icon" when empty
	type  string // the MIME type, such as "image/svg+xml"
	sizes string // such as "32x32" or "180x180"
	media string
}

// apple_touch_icon returns an Icon with the rel apple-touch-icon and, when
// given, sizes such as "180x180".
pub fn apple_touch_icon(href string, sizes ...string) Icon {
	return Icon{
		href:  href
		rel:   'apple-touch-icon'
		sizes: if sizes.len > 0 { sizes[0] } else { '' }
	}
}

// Preload is a <link rel="preload"> hint. Its href renders as it is.
pub struct Preload {
pub:
	href string // such as "/fonts/inter.woff2"
	as   string // the destination: "font", "style", "script" or "image"
	type string // such as "font/woff2"
	// cross_origin sets the crossorigin attribute, such as "anonymous". A
	// font without one gets a bare crossorigin, since browsers fetch fonts
	// in CORS mode.
	cross_origin string
	media        string
}

// Feed is an RSS or Atom <link rel="alternate"> tag. Its href renders as
// it is.
pub struct Feed {
pub:
	href  string // such as "/feed.atom"
	type  string // "application/atom+xml" or "application/rss+xml"
	title string
}

// rss returns a Feed of the type application/rss+xml.
pub fn rss(href string, title string) Feed {
	return Feed{
		href:  href
		type:  'application/rss+xml'
		title: title
	}
}

// atom returns a Feed of the type application/atom+xml.
pub fn atom(href string, title string) Feed {
	return Feed{
		href:  href
		type:  'application/atom+xml'
		title: title
	}
}

// Image is an Open Graph image. A path such as "/images/hero.jpg"
// resolves to a full URL against the application's root.
pub struct Image {
pub:
	url    string
	alt    string // og:image:alt and twitter:image:alt
	width  int    // rendered when width and height are both positive
	height int
}

// Link is a <link> element. A path in href resolves to a full URL against
// the application's root.
pub struct Link {
pub:
	rel          string // such as "alternate", "prev", "next" or "search"
	href         string
	hreflang     string // the linked page's language, such as "fr"
	type         string
	sizes        string
	as           string
	media        string
	title        string
	cross_origin string
}

// Canonical is a page's canonical <link>, made with current_url or
// canonical_url.
pub struct Canonical {
	url  string
	keep []string
}

// current_url returns a Canonical to the request's URL without its query
// string but for the parameters in keep, such as "page" for a paginated
// list: /posts?utm_source=news is /posts.
pub fn current_url(keep ...string) Canonical {
	return Canonical{
		keep: keep
	}
}

// canonical_url returns a Canonical to a URL, or a path such as "/posts/1".
pub fn canonical_url(url string) Canonical {
	return Canonical{
		url: url
	}
}

// Paginator gives the URLs of a page's neighbors, for paginated. Every
// paginator in module pagination has them.
pub interface Paginator {
	page_name() string
	previous_page_url() string
	next_page_url() string
}

// paginated returns a Head with the paginator's page parameter kept in the
// canonical link, and prev and next links to the pages that exist:
//
//	head.merge(r, head.paginated(posts))
pub fn paginated(p Paginator) Head {
	name := if p.page_name() != '' { p.page_name() } else { 'page' }
	mut links := []Link{}
	prev := p.previous_page_url()
	if prev != '' {
		links << Link{
			rel:  'prev'
			href: prev
		}
	}
	next := p.next_page_url()
	if next != '' {
		links << Link{
			rel:  'next'
			href: next
		}
	}
	return Head{
		canonical: current_url(name)
		links:     links
	}
}

// Schema is JSON-LD structured data, made with schema.
pub struct Schema {
	kind      string
	type_name string
	document  jinja.Value
}

// schema returns a value's JSON-LD: a type from module head.jsonld, or any
// struct or map with a schema_type method that names its schema.org type.
// Its fields become the document's properties, as module jsontext writes
// them, so leave unset fields out with `@[omitempty]`:
//
//	struct JobPosting {
//		title string
//	}
//
//	fn (JobPosting) schema_type() string { return 'JobPosting' }
//
// Rendering fails for a schema with an empty type, or a null or empty
// value anywhere, naming the field.
pub fn schema[T](v T) Schema {
	return Schema{
		kind:      v.schema_type()
		type_name: typeof[T]().name
		document:  jsontext.value(v)
	}
}

// Config is the head that every page of the application starts from.
pub struct Config {
pub:
	// defaults is every page's head.
	defaults Head
	// errors returns the head of the error pages of a status, such as
	// robots rules that keep them out of search results. Its fields win
	// over the route's and the handler's. An error page's title defaults
	// to the status's reason, such as "Not Found", and it has no
	// canonical link unless errors gives one.
	errors fn (status int) Head = unsafe { nil }
}

// Page is the application and the request that a head renders for.
pub struct Page {
pub:
	name  string // the application's name, which the default title template appends
	root  string // the application's URL, such as "https://example.com"
	path  string // the request's escaped path, for current_url
	query string // the request's query string, without the ?
}

const state_key = 'laravel.head'

// State is the head of one request: the application's metadata and what
// routes and handlers merged.
@[heap]
struct State {
	config Config
	page   Page
mut:
	mu     sync.Mutex
	merged ?Head
	status int
}

// new_context attaches a request's head to ctx, starting from cfg. Laravel
// calls it for every request it handles.
pub fn new_context(ctx context.Context, cfg Config, page Page) context.Context {
	return context.with_value(ctx, state_key, context.Any(&State{
		config: cfg
		page:   page
	}))
}

fn from(ctx context.Context, caller string) &State {
	if found := ctx.value(state_key) {
		if found is &State {
			return found
		}
	}
	panic('head.${caller} needs the context of a request that Laravel handles: pass r, or the ctx a handler or middleware passes on')
}

// merge lays h over the head of the request in ctx; in a handler, pass r.
// A later call wins over an earlier one, so a handler's metadata wins over
// its middleware's and its route's. Merge before the page renders, which
// it does when the handler returns a view or an Inertia page. merge panics
// for a ctx that isn't a request's that Laravel handles.
pub fn merge(ctx context.Context, h Head) {
	mut st := from(ctx, 'merge')
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	current := st.merged or { Head{} }
	st.merged = overlay(current, h)
}

// error_page marks the request in ctx as an error page of a status: its
// title defaults to the status's reason, and Config.errors lays over the
// route's and the handler's metadata. Laravel calls it for error views and
// Inertia error pages; an error response of your own may call it too.
pub fn error_page(ctx context.Context, status int) {
	mut st := from(ctx, 'error_page')
	st.mu.lock()
	defer {
		st.mu.unlock()
	}
	st.status = status
}

// overlay returns low with high's values over it.
fn overlay(low Head, high Head) Head {
	pick := fn (low string, high string) string {
		return if high != '' { high } else { low }
	}
	mut meta := low.meta.clone()
	if high.meta.len > 0 {
		for k, v in high.meta {
			meta[k] = v
		}
	}
	mut schemas := low.schemas.clone()
	schemas << high.schemas
	return Head{
		title:          pick(low.title, high.title)
		title_template: pick(low.title_template, high.title_template)
		description:    pick(low.description, high.description)
		canonical:      if c := high.canonical { ?Canonical(c) } else { low.canonical }
		robots:         pick(low.robots, high.robots)
		type:           pick(low.type, high.type)
		site_name:      pick(low.site_name, high.site_name)
		images:         if high.images.len > 0 { high.images.clone() } else { low.images }
		twitter_card:   pick(low.twitter_card, high.twitter_card)
		theme_colors:   merge_by(low.theme_colors, high.theme_colors, fn (a ThemeColor, b ThemeColor) bool {
			return a.media == b.media
		})
		icons:          merge_by(low.icons, high.icons, fn (a Icon, b Icon) bool {
			return icon_rel(a) == icon_rel(b) && a.href == b.href && a.sizes == b.sizes
				&& a.media == b.media
		})
		manifest:       pick(low.manifest, high.manifest)
		preconnect:     merge_by(low.preconnect, high.preconnect, fn (a string, b string) bool {
			return a == b
		})
		preloads:       merge_by(low.preloads, high.preloads, fn (a Preload, b Preload) bool {
			return a.href == b.href && a.as == b.as
		})
		feeds:          merge_by(low.feeds, high.feeds, fn (a Feed, b Feed) bool {
			return a.href == b.href && a.type == b.type
		})
		meta:           meta
		links:          merge_by(low.links, high.links, same_link)
		schemas:        schemas
	}
}

fn icon_rel(i Icon) string {
	return if i.rel != '' { i.rel } else { 'icon' }
}

fn same_link(a Link, b Link) bool {
	if a.rel != b.rel {
		return false
	}
	if a.hreflang != '' || b.hreflang != '' || a.rel in ['prev', 'next', 'canonical', 'manifest'] {
		return a.hreflang == b.hreflang
	}
	return a.href == b.href && a.type == b.type && a.sizes == b.sizes && a.media == b.media
}

fn merge_by[T](low []T, high []T, same fn (a T, b T) bool) []T {
	mut merged := low.clone()
	for item in high {
		mut at := -1
		for i, existing in merged {
			if same(existing, item) {
				at = i
				break
			}
		}
		if at >= 0 {
			merged[at] = item
		} else {
			merged << item
		}
	}
	return merged
}
