# Relationships

- [Introduction](#introduction)
- [Defining Relationships](#defining-relationships)
    - [One to One](#one-to-one)
    - [One to Many](#one-to-many)
    - [One to Many (Inverse) / Belongs To](#one-to-many-inverse--belongs-to)
    - [Has One of Many](#has-one-of-many)
    - [Has One Through and Has Many Through](#has-one-through-and-has-many-through)
- [Many to Many Relationships](#many-to-many-relationships)
    - [Retrieving Intermediate Table Columns](#retrieving-intermediate-table-columns)
- [Polymorphic Relationships](#polymorphic-relationships)
- [Querying Relations](#querying-relations)
    - [Querying Relationship Existence](#querying-relationship-existence)
    - [Aggregating Related Models](#aggregating-related-models)
- [Eager Loading](#eager-loading)
    - [Constraining Eager Loads](#constraining-eager-loads)
    - [Lazy Eager Loading](#lazy-eager-loading)
- [Inserting and Updating Related Models](#inserting-and-updating-related-models)
    - [Many to Many Relationships](#updating-many-to-many-relationships)

<a name="introduction"></a>
## Introduction

Database tables are often related to one another. A relationship is a
field with an attribute: one related model is an optional reference, and
many are an optional list. `none` is a relationship that isn't loaded, so
reading a relationship's field never runs a query; `with` loads the ones
you name, with one query each however many models there are.

<a name="defining-relationships"></a>
## Defining Relationships

<a name="one-to-one"></a>
### One to One

```v
pub struct User {
pub mut:
	id    i64
	name  string
	phone ?&Phone @[laravel.model.HasOne]
}

pub struct Phone {
pub mut:
	id      i64
	user_id i64
	number  string
}
```

The foreign key is the parent's name in snake case with `_id`. Name others
with `@[laravel.model.HasOne(foreign_key: 'owner_id', local_key: 'id')]`.

<a name="one-to-many"></a>
### One to Many

```v
pub struct Post {
pub mut:
	id       i64
	title    string
	comments ?[]Comment @[laravel.model.HasMany]
}
```

<a name="one-to-many-inverse--belongs-to"></a>
### One to Many (Inverse) / Belongs To

```v
pub struct Comment {
pub mut:
	id      i64
	post_id i64
	body    string
	post    ?&Post @[laravel.model.BelongsTo]
}
```

`@[laravel.model.BelongsTo(foreign_key: 'author_id')]` names the foreign
key.

<a name="has-one-of-many"></a>
### Has One of Many

```v
latest_order  ?&Order @[laravel.model.HasOne(of_many: 'latest')]
largest_order ?&Order @[laravel.model.HasOne(of_many: 'max:price')]
```

`of_many` is `latest`, `oldest`, `max:column` or `min:column`.

<a name="has-one-through-and-has-many-through"></a>
### Has One Through and Has Many Through

```v
pub struct Application {
pub mut:
	id          i64
	deployments ?[]Deployment @[laravel.model.HasManyThrough(through: 'environments.deployments')]
}
```

<a name="many-to-many-relationships"></a>
## Many to Many Relationships

```v
pub struct User {
pub mut:
	id    i64
	roles ?[]Role @[laravel.model.BelongsToMany]
}
```

The join table is the two models' names in alphabetical order, such as
`role_user`. Name it and its columns with
`@[laravel.model.BelongsToMany(table: 'user_roles', parent_column: 'user_id', related_column: 'role_id')]`.

<a name="retrieving-intermediate-table-columns"></a>
### Retrieving Intermediate Table Columns

A join-row model reads a related model with its row of the join table: a
struct that embeds the model and marks a struct of the join row's columns.
A join row that declares `created_at` and `updated_at` gets them stamped.

```v
pub struct Tagging {
pub mut:
	created_at time.Time
}

pub struct ArticleTag {
	Tag
	join Tagging @[laravel.model.Join]
}
```

<a name="polymorphic-relationships"></a>
## Polymorphic Relationships

A `MorphTo` field holds one of several models, as an optional sum type of
them. Its columns are the field's name followed by `_type` and `_id`, and
the type column holds each model's morph name: its name in snake case, or
what a `morph_name` method returns.

```v
pub type Commentable = Post | Video

pub struct Comment {
pub mut:
	id               i64
	body             string
	commentable_type string
	commentable_id   i64
	commentable      ?Commentable @[laravel.model.MorphTo]
}

pub struct Post {
pub mut:
	id       i64
	title    string
	comments ?[]Comment @[laravel.model.MorphMany(name: 'commentable')]
	tags     ?[]Tag     @[laravel.model.MorphToMany(name: 'taggable')]
}
```

`MorphOne`, `MorphMany`, `MorphToMany` and `MorphedByMany` read their rows
by the parent's morph name. `model.find_morph[Commentable](r, 'post', key)`
finds a model by its morph name and key.

<a name="querying-relations"></a>
## Querying Relations

`model.related` queries one model's related models, with every clause of
a model query:

```v
recent := model.related[models.Comment, models.Post](post, 'comments').latest('id').limit(5).get(r)!
```

<a name="querying-relationship-existence"></a>
### Querying Relationship Existence

```v
posts := model.query[models.Post]().has('comments').get(r)!
lonely := model.query[models.Post]().doesnt_have('comments').get(r)!

popular := model.where_has[models.Post, models.Comment](model.query[models.Post](), 'comments',
	fn (q model.Builder[models.Comment]) model.Builder[models.Comment] {
	return q.where_like('body', 'great%', false)
}).get(r)!

mine := model.where_belongs_to(model.query[models.Post](), 'user', user).get(r)!
```

`has_count`, `where_relation`, `where_doesnt_have` and `where_has_count`
narrow them further, and `order_by_count` sorts by a relationship's size.

<a name="aggregating-related-models"></a>
### Aggregating Related Models

Fields marked `WithCount`, `WithSum`, `WithAvg`, `WithMin`, `WithMax` or
`WithExists` hold aggregates of a relationship, filled by `with_count`
and its relatives:

```v
pub struct Post {
pub mut:
	id             i64
	comments       ?[]Comment @[laravel.model.HasMany]
	comments_count ?int       @[laravel.model.WithCount]
}

posts := model.query[models.Post]().with_count(['comments']).get(r)!
for post in posts {
	println(post.comments_count or { 0 })
}
```

`model.load_count` fills them on a model you have.

<a name="eager-loading"></a>
## Eager Loading

```v
posts := model.query[models.Post]().with(['user', 'comments.user']).get(r)!
for post in posts {
	author := post.user or { continue }
	println('${post.title} by ${author.name}')
}
```

A dot loads a relationship of the related models.

<a name="constraining-eager-loads"></a>
### Constraining Eager Loads

```v
posts := model.with_query[models.Post, models.Comment](model.query[models.Post](), 'comments',
	fn (q model.Builder[models.Comment]) model.Builder[models.Comment] {
	return q.latest('id').limit(3)
}).get(r)!
```

A limit in an eager load counts for each parent: each post gets its three
latest comments.

<a name="lazy-eager-loading"></a>
### Lazy Eager Loading

```v
model.load(r, mut post, ['comments'])!
model.load_many(r, mut posts, ['user'])!
model.load_missing(r, mut post, ['comments'])! // only what isn't loaded
```

<a name="inserting-and-updating-related-models"></a>
## Inserting and Updating Related Models

```v
mut comment := models.Comment{
	body: 'A new comment.'
}
model.create_related(r, post, 'comments', mut comment)! // sets post_id

model.associate(mut comment, 'post', post)! // sets the foreign key
model.save(r, mut comment)!
```

<a name="updating-many-to-many-relationships"></a>
### Many to Many Relationships

```v
model.attach(r, user, 'roles', [i64(1), 2])!
model.detach(r, user, 'roles', [i64(1)])!
model.sync(r, user, 'roles', [i64(1), 2, 3])!
model.toggle(r, user, 'roles', [i64(2)])!
model.attach_with(r, user, 'roles', {
	i64(1): db.Values({
		'expires_at': db.Value(expiry)
	})
})!
```

`sync_with` and `update_join_row` set the join table's own columns.
