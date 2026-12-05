// Module jsonld has common schema.org types for JSON-LD structured data,
// which search engines use for rich results such as a product's price and
// stock. Give them to a head with head.schema:
//
//	head.merge(r, head.Head{
//		schemas: [
//			head.schema(jsonld.Product{
//				name:   'Running shoes'
//				offers: jsonld.Offer{ price: '49.99', currency: 'USD', availability: jsonld.in_stock }
//			}),
//		]
//	})
//
// Fields left at their zero value are left out. For a schema.org type
// this module lacks, use a Thing, or a struct of your own with a
// schema_type method.
module jsonld

import time
import laravel.jinja
import laravel.jsontext

// Property is a value of a Thing's property.
pub type Property = Thing | []Property | []string | bool | f64 | i64 | int | jinja.Value | string

// Thing is any schema.org object, as a map of its properties with its type
// under "@type":
//
//	jsonld.thing({'@type': 'Recipe', 'name': 'Pancakes', 'recipeYield': 4})
pub type Thing = map[string]Property

// thing returns its properties as a Thing, giving a map literal of mixed
// types its type.
pub fn thing(properties Thing) Thing {
	return properties
}

// schema_type returns the Thing's "@type", or '' when it has none.
pub fn (t Thing) schema_type() string {
	kind := t['@type'] or { return '' }
	return if kind is string { kind } else { '' }
}

// Article is a schema.org Article, such as a news story or an essay.
pub struct Article {
pub:
	headline       string        @[omitempty]
	description    string        @[omitempty]
	image          string        @[omitempty]
	url            string        @[omitempty]
	author         ?Person       @[omitempty]
	publisher      ?Organization @[omitempty]
	date_published ?time.Time    @[json: 'datePublished'; omitempty]
	date_modified  ?time.Time    @[json: 'dateModified'; omitempty]
}

pub fn (Article) schema_type() string {
	return 'Article'
}

pub fn (a Article) json_value() jinja.Value {
	return typed(a.schema_type(), jsontext.fields(a))
}

// BlogPosting is a schema.org BlogPosting.
pub struct BlogPosting {
	Article
}

pub fn (BlogPosting) schema_type() string {
	return 'BlogPosting'
}

pub fn (p BlogPosting) json_value() jinja.Value {
	return typed(p.schema_type(), jsontext.fields(p.Article))
}

// Product is a schema.org Product for sale.
pub struct Product {
pub:
	name        string @[omitempty]
	description string @[omitempty]
	image       string @[omitempty]
	sku         string @[omitempty]
	brand       ?Brand @[omitempty]
	offers      ?Offer @[omitempty]
}

pub fn (Product) schema_type() string {
	return 'Product'
}

pub fn (p Product) json_value() jinja.Value {
	return typed(p.schema_type(), jsontext.fields(p))
}

// Offer is a schema.org Offer to sell a Product.
pub struct Offer {
pub:
	price        string @[omitempty] // a decimal, such as "19.99"
	currency     string @[json: 'priceCurrency'; omitempty] // an ISO 4217 code, such as "USD"
	availability string @[omitempty] // one of the availability constants, such as jsonld.in_stock
	url          string @[omitempty]
}

pub fn (Offer) schema_type() string {
	return 'Offer'
}

pub fn (o Offer) json_value() jinja.Value {
	return typed(o.schema_type(), jsontext.fields(o))
}

// The schema.org ItemAvailability URLs, for an Offer's availability.
pub const in_stock = 'https://schema.org/InStock'
pub const out_of_stock = 'https://schema.org/OutOfStock'
pub const pre_order = 'https://schema.org/PreOrder'
pub const back_order = 'https://schema.org/BackOrder'
pub const discontinued = 'https://schema.org/Discontinued'
pub const limited_availability = 'https://schema.org/LimitedAvailability'
pub const online_only = 'https://schema.org/OnlineOnly'
pub const sold_out = 'https://schema.org/SoldOut'

// Brand is a schema.org Brand of a Product.
pub struct Brand {
pub:
	name string @[omitempty]
	logo string @[omitempty]
}

pub fn (Brand) schema_type() string {
	return 'Brand'
}

pub fn (b Brand) json_value() jinja.Value {
	return typed(b.schema_type(), jsontext.fields(b))
}

// Organization is a schema.org Organization, such as a company or a
// publisher.
pub struct Organization {
pub:
	name string @[omitempty]
	url  string @[omitempty]
	logo string @[omitempty]
	// same_as lists the URLs of the organization's profiles elsewhere,
	// such as social networks.
	same_as []string @[json: 'sameAs'; omitempty]
}

pub fn (Organization) schema_type() string {
	return 'Organization'
}

pub fn (o Organization) json_value() jinja.Value {
	return typed(o.schema_type(), jsontext.fields(o))
}

// Person is a schema.org Person, such as an article's author.
pub struct Person {
pub:
	name  string @[omitempty]
	url   string @[omitempty]
	image string @[omitempty]
	// same_as lists the URLs of the person's profiles elsewhere.
	same_as []string @[json: 'sameAs'; omitempty]
}

pub fn (Person) schema_type() string {
	return 'Person'
}

pub fn (p Person) json_value() jinja.Value {
	return typed(p.schema_type(), jsontext.fields(p))
}

// WebPage is a schema.org WebPage.
pub struct WebPage {
pub:
	name        string @[omitempty]
	description string @[omitempty]
	url         string @[omitempty]
}

pub fn (WebPage) schema_type() string {
	return 'WebPage'
}

pub fn (p WebPage) json_value() jinja.Value {
	return typed(p.schema_type(), jsontext.fields(p))
}

// WebSite is a schema.org WebSite.
pub struct WebSite {
pub:
	name string @[omitempty]
	url  string @[omitempty]
}

pub fn (WebSite) schema_type() string {
	return 'WebSite'
}

pub fn (s WebSite) json_value() jinja.Value {
	return typed(s.schema_type(), jsontext.fields(s))
}

// Breadcrumb is one page of Breadcrumbs.
pub struct Breadcrumb {
pub:
	name string
	url  string
}

// Breadcrumbs is a schema.org BreadcrumbList, the trail from the home page
// to the page:
//
//	jsonld.Breadcrumbs([jsonld.Breadcrumb{'Home', 'https://example.com'}, jsonld.Breadcrumb{'Shop', 'https://example.com/shop'}])
pub type Breadcrumbs = []Breadcrumb

pub fn (Breadcrumbs) schema_type() string {
	return 'BreadcrumbList'
}

// json_value writes the list with positions from 1.
pub fn (b Breadcrumbs) json_value() jinja.Value {
	mut items := []jinja.Value{}
	for i, crumb in b {
		mut item := jinja.new_value_map()
		item.insert(jinja.from_str('@type'), jinja.from_str('ListItem'))
		item.insert(jinja.from_str('position'), jinja.from_int(i + 1))
		item.insert(jinja.from_str('name'), jinja.from_str(crumb.name))
		item.insert(jinja.from_str('item'), jinja.from_str(crumb.url))
		items << jinja.from_map(item)
	}
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('@type'), jinja.from_str(b.schema_type()))
	m.insert(jinja.from_str('itemListElement'), jinja.from_seq(items))
	return jinja.from_map(m)
}

// Question is one question and its answer in an FAQ.
pub struct Question {
pub:
	question string
	answer   string
}

// FAQ is a schema.org FAQPage of questions and their answers:
//
//	jsonld.FAQ([jsonld.Question{'Is it free?', 'Yes, it is open source.'}])
pub type FAQ = []Question

pub fn (FAQ) schema_type() string {
	return 'FAQPage'
}

pub fn (f FAQ) json_value() jinja.Value {
	mut questions := []jinja.Value{}
	for q in f {
		mut answer := jinja.new_value_map()
		answer.insert(jinja.from_str('@type'), jinja.from_str('Answer'))
		answer.insert(jinja.from_str('text'), jinja.from_str(q.answer))
		mut question := jinja.new_value_map()
		question.insert(jinja.from_str('@type'), jinja.from_str('Question'))
		question.insert(jinja.from_str('name'), jinja.from_str(q.question))
		question.insert(jinja.from_str('acceptedAnswer'), jinja.from_map(answer))
		questions << jinja.from_map(question)
	}
	mut m := jinja.new_value_map()
	m.insert(jinja.from_str('@type'), jinja.from_str(f.schema_type()))
	m.insert(jinja.from_str('mainEntity'), jinja.from_seq(questions))
	return jinja.from_map(m)
}

// typed returns a value's properties with its @type, keys sorted, so a
// value inside another keeps its type.
fn typed(kind string, properties jinja.Value) jinja.Value {
	mut m := jinja.new_value_map()
	mut it := properties.try_iter() or { return properties }
	for {
		key := it.next() or { break }
		m.insert(key, properties.get_item(key) or { jinja.none_value })
	}
	m.insert(jinja.from_str('@type'), jinja.from_str(kind))
	return jsontext.sorted(jinja.from_map(m))
}
