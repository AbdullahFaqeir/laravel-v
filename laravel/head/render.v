module head

import context
import crypto.sha256
import net.http
import net.urllib
import laravel.jinja
import laravel.jsontext

// render returns the head tags of the request in ctx as HTML, one per
// line. The heads given lay over the route's and the handler's. Views
// render it with the head() helper; a response of your own may call it.
//
// It fails when the title template doesn't hold %s once, or a schema has
// an empty type, isn't a JSON object or holds a null or empty value. It
// panics for a ctx that isn't a request's that Laravel handles.
pub fn render(ctx context.Context, above ...Head) !string {
	mut st := from(ctx, 'render')
	found := st.tags(above)!
	return found.map('<' + it.element + it.rest).join('\n')
}

// tags returns the head tags of the request in ctx, each with a
// data-inertia attribute that Inertia's client matches tags by when the
// head changes between visits. It fails as render does.
pub fn tags(ctx context.Context) ![]string {
	mut st := from(ctx, 'tags')
	found := st.tags([])!
	return found.map('<' + it.element + ' data-inertia="' + escape(it.key) + '"' + it.rest)
}

// Tag is one element of the head: its name, the rest of its markup, and
// the key that tells it from the head's other tags.
struct Tag {
	key     string
	element string
	rest    string
}

fn (mut st State) tags(above []Head) ![]Tag {
	st.mu.lock()
	mut own := st.merged or { Head{} }
	status := st.status
	st.mu.unlock()

	for h in above {
		own = overlay(own, h)
	}
	mut failure := Head{}
	if status != 0 {
		failure = Head{
			title: reason(status)
		}
		if !isnil(st.config.errors) {
			failure = overlay(failure, st.config.errors(status))
		}
	}
	defaults := st.config.defaults
	page := st.page
	h := overlay(overlay(defaults, own), failure)

	template := if h.title_template != '' { h.title_template } else { '%s · ' + page.name }
	if template.count('%s') != 1 {
		return error('head: the title template "${template}" must hold %s once')
	}
	mut title := if defaults.title != '' { defaults.title } else { page.name }
	if own.title != '' || failure.title != '' {
		title = template.replace_once('%s', h.title)
	}

	canonical := if status != 0 { failure.canonical } else { h.canonical }

	mut b := Builder{
		entries: h.meta
		root:    page.root
	}
	b.add(Tag{'title', 'title', '>' + escape(title) + '</title>'})
	b.meta('description', h.description)
	if c := canonical {
		b.link(Link{ rel: 'canonical', href: c.href(page) }, 'canonical')
	}
	b.meta('robots', h.robots)
	b.theme_colors(h.theme_colors)
	b.icons(h.icons)
	if h.manifest != '' {
		b.add(Tag{'manifest', 'link', attributes('rel', 'manifest', 'href', h.manifest) + '>'})
	}
	for origin in h.preconnect {
		if origin == '' {
			continue
		}
		b.add(Tag{'preconnect:' + origin, 'link', attributes('rel', 'preconnect', 'href',
			origin) + '>'})
	}
	b.preloads(h.preloads)
	b.feeds(h.feeds)
	b.open_graph(h, title)
	b.twitter(h, title)
	mut names := h.meta.keys()
	jsontext.sort_keys(mut names)
	for name in names {
		b.meta(name, '')
	}
	for link in h.links {
		b.link(link, link_key(link))
	}
	for s in h.schemas {
		document := json_ld(s)!
		sum := sha256.sum256(document.bytes())
		b.add(Tag{'schema:' + sum[..8].hex(), 'script', ' type="application/ld+json">' + document +
			'</script>'})
	}
	return b.tags
}

// reason returns a status's phrase, such as "Not Found", as web's.
fn reason(status int) string {
	return match status {
		413 { 'Content Too Large' }
		414 { 'URI Too Long' }
		416 { 'Range Not Satisfiable' }
		419 { 'Page Expired' }
		422 { 'Unprocessable Content' }
		500 { 'Server Error' }
		else { if http.status_from_int(status).str() != '' { http.status_from_int(status).str() } else { 'Error' } }
	}
}

// open_graph adds the Open Graph tags, when the head has any.
fn (mut b Builder) open_graph(h Head, title string) {
	if h.type == '' && h.site_name == '' && h.images.len == 0 && !b.has_meta('og:') {
		return
	}
	b.meta('og:type', h.type)
	b.meta('og:site_name', h.site_name)
	b.meta('og:title', title)
	b.meta('og:description', h.description)
	for i, image in h.images {
		key := 'og:image:${i}'
		b.add(Tag{key, 'meta', attributes('property', 'og:image', 'content', b.absolute(image.url)) +
			'>'})
		b.extra(key + ':alt', 'og:image:alt', image.alt)
		if image.width > 0 && image.height > 0 {
			b.extra(key + ':width', 'og:image:width', image.width.str())
			b.extra(key + ':height', 'og:image:height', image.height.str())
		}
	}
}

// twitter adds the Twitter card's tags, when the head has one, falling
// back to the Open Graph title and description.
fn (mut b Builder) twitter(h Head, title string) {
	if h.twitter_card == '' && !b.has_meta('twitter:') {
		return
	}
	b.meta('twitter:card', h.twitter_card)
	b.meta('twitter:title', b.value('og:title', title))
	b.meta('twitter:description', b.value('og:description', h.description))
	if h.images.len > 0 {
		b.meta('twitter:image', b.absolute(h.images[0].url))
		b.meta('twitter:image:alt', h.images[0].alt)
	}
}

// href returns the canonical link's URL.
fn (c Canonical) href(page Page) string {
	if c.url != '' {
		return absolute(page.root, c.url)
	}
	query := urllib.parse_query(page.query) or { urllib.new_values() }
	mut kept := []string{}
	for name in c.keep {
		for value in query.get_all(name) {
			kept << urllib.query_escape(name) + '=' + urllib.query_escape(value)
		}
	}
	mut href := page.root + page.path
	if kept.len > 0 {
		href += '?' + kept.join('&')
	}
	return href
}

// Builder collects a head's tags, once each.
struct Builder {
	entries map[string]string
	root    string
mut:
	tags []Tag
}

fn (mut b Builder) add(t Tag) {
	if !b.tags.any(it.key == t.key) {
		b.tags << t
	}
}

// value returns the meta entry with the name, or else fallback.
fn (b &Builder) value(name string, fallback string) string {
	v := b.entries[name] or { '' }
	return if v != '' { v } else { fallback }
}

fn (b &Builder) has_meta(prefix string) bool {
	for name, _ in b.entries {
		if name.starts_with(prefix) {
			return true
		}
	}
	return false
}

// meta adds the <meta> tag with the name, whose content is the meta entry
// with the name, or else fallback. A tag without content is left out.
fn (mut b Builder) meta(name string, fallback string) {
	b.extra(name, name, b.value(name, fallback))
}

// extra adds a <meta> tag under its own key.
fn (mut b Builder) extra(key string, name string, content string) {
	if content == '' {
		return
	}
	attribute := if property(name) { 'property' } else { 'name' }
	b.add(Tag{key, 'meta', attributes(attribute, name, 'content', content) + '>'})
}

fn (mut b Builder) theme_colors(colors []ThemeColor) {
	for tc in colors {
		if tc.media == '' {
			b.meta('theme-color', tc.color)
			continue
		}
		if tc.color == '' {
			continue
		}
		b.add(Tag{'theme-color:' + tc.media, 'meta', attributes('name', 'theme-color', 'content',
			tc.color, 'media', tc.media) + '>'})
	}
}

fn (mut b Builder) icons(icons []Icon) {
	for icon in icons {
		if icon.href == '' {
			continue
		}
		rel := icon_rel(icon)
		mut attrs := attributes('rel', rel, 'href', icon.href)
		if icon.type != '' {
			attrs += attributes('type', icon.type)
		}
		if icon.sizes != '' {
			attrs += attributes('sizes', icon.sizes)
		}
		if icon.media != '' {
			attrs += attributes('media', icon.media)
		}
		key := 'icon:' + rel + ':' + icon.href + ':' + icon.sizes + ':' + icon.media
		b.add(Tag{key, 'link', attrs + '>'})
	}
}

fn (mut b Builder) preloads(preloads []Preload) {
	for p in preloads {
		if p.href == '' || p.as == '' {
			continue
		}
		mut attrs := attributes('rel', 'preload', 'href', p.href, 'as', p.as)
		if p.type != '' {
			attrs += attributes('type', p.type)
		}
		if p.cross_origin != '' {
			attrs += attributes('crossorigin', p.cross_origin)
		} else if p.as == 'font' {
			attrs += ' crossorigin'
		}
		if p.media != '' {
			attrs += attributes('media', p.media)
		}
		b.add(Tag{'preload:' + p.as + ':' + p.href, 'link', attrs + '>'})
	}
}

fn (mut b Builder) feeds(feeds []Feed) {
	for f in feeds {
		if f.href == '' || f.type == '' {
			continue
		}
		mut attrs := attributes('rel', 'alternate', 'type', f.type)
		if f.title != '' {
			attrs += attributes('title', f.title)
		}
		attrs += attributes('href', f.href)
		b.add(Tag{'feed:' + f.type + ':' + f.href, 'link', attrs + '>'})
	}
}

fn (mut b Builder) link(link Link, key string) {
	mut attrs := attributes('rel', link.rel, 'href', b.absolute(link.href))
	for pair in [['hreflang', link.hreflang], ['type', link.type], ['sizes', link.sizes],
		['as', link.as], ['media', link.media], ['title', link.title],
		['crossorigin', link.cross_origin]] {
		if pair[1] != '' {
			attrs += attributes(pair[0], pair[1])
		}
	}
	b.add(Tag{key, 'link', attrs + '>'})
}

fn link_key(link Link) string {
	if link.hreflang != '' || link.rel in ['prev', 'next', 'canonical', 'manifest'] {
		return 'link:' + link.rel + ':' + link.hreflang
	}
	return 'link:' + link.rel + ':' + link.href + ':' + link.type + ':' + link.sizes + ':' +
		link.media
}

fn (b &Builder) absolute(path string) string {
	return absolute(b.root, path)
}

// absolute returns path as a full URL against root, unless it's one
// already.
fn absolute(root string, path string) string {
	if path.starts_with('http://') || path.starts_with('https://') || path.starts_with('//')
		|| root == '' {
		return path
	}
	return root.trim_right('/') + '/' + path.trim_left('/')
}

// property reports whether a <meta> tag's name is an Open Graph property,
// which renders with property rather than name.
fn property(name string) bool {
	for prefix in ['og:', 'article:', 'book:', 'profile:', 'music:', 'video:', 'fb:'] {
		if name.starts_with(prefix) {
			return true
		}
	}
	return false
}

// attributes renders names and values in pairs as HTML attributes, each
// with a leading space.
fn attributes(pairs ...string) string {
	mut out := ''
	for i := 0; i < pairs.len; i += 2 {
		out += ' ' + pairs[i] + '="' + escape(pairs[i + 1]) + '"'
	}
	return out
}

// json_ld returns a schema's JSON-LD document, with its @context and @type
// first, escaped to sit inside a <script> element.
fn json_ld(s Schema) !string {
	kind := s.kind
	if kind.trim_space() == '' {
		return error('head: a ${s.type_name} schema has an empty @type')
	}
	if s.document.kind() != .map {
		return error("head: the ${kind} schema doesn't encode as a JSON object")
	}
	path, problem := empty(s.document, '')
	if problem != '' {
		return error('head: the ${kind} schema has ${problem} at ${path}: leave the field out instead')
	}
	mut keys := []string{}
	mut properties := map[string]jinja.Value{}
	for key in map_keys(s.document) {
		if key == '@context' || key == '@type' {
			continue
		}
		keys << key
		properties[key] = s.document.get_attr(key) or { jinja.none_value }
	}
	keys << '@context'
	properties['@context'] = jinja.from_str('https://schema.org')
	keys << '@type'
	properties['@type'] = jinja.from_str(kind)
	jsontext.sort_keys(mut keys)
	mut m := jinja.new_value_map()
	for key in keys {
		m.insert(jinja.from_str(key), properties[key] or { jinja.none_value })
	}
	return jinja.marshal(jinja.from_map(m), escape_html: true)
}

fn map_keys(v jinja.Value) []string {
	mut keys := []string{}
	mut it := v.try_iter() or { return keys }
	for {
		key := it.next() or { break }
		keys << key.as_str() or { key.str() }
	}
	return keys
}

// empty returns the path of the first null or empty value in a document,
// depth first, and what it holds.
fn empty(v jinja.Value, path string) (string, string) {
	match v.kind() {
		.none_, .undefined {
			return path, 'a null value'
		}
		.string {
			if (v.as_str() or { '' }) == '' {
				return path, 'an empty string'
			}
		}
		.seq, .iterable {
			mut it := v.try_iter() or { return '', '' }
			items := it.collect()
			if items.len == 0 {
				return path, 'an empty list'
			}
			for i, item in items {
				p, problem := empty(item, path + '[${i}]')
				if problem != '' {
					return p, problem
				}
			}
		}
		.map {
			mut keys := map_keys(v)
			if keys.len == 0 {
				return path, 'an empty object'
			}
			jsontext.sort_keys(mut keys)
			for key in keys {
				at := if path == '' { key } else { path + '.' + key }
				p, problem := empty(v.get_attr(key) or { jinja.none_value }, at)
				if problem != '' {
					return p, problem
				}
			}
		}
		else {}
	}
	return '', ''
}

// escape escapes text for the head's markup with the entities Laravel
// writes, such as &#039; for an apostrophe.
pub fn escape(s string) string {
	return s.replace_each(['&', '&amp;', '<', '&lt;', '>', '&gt;', '"', '&quot;', "'", '&#039;'])
}
