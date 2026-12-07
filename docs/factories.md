# Model Factories

- [Introduction](#introduction)
- [Defining Model Factories](#defining-model-factories)
    - [Factory States](#factory-states)
    - [Sequences](#sequences)
    - [Factory Callbacks](#factory-callbacks)
- [Creating Models Using Factories](#creating-models-using-factories)
    - [Instantiating Models](#instantiating-models)
    - [Persisting Models](#persisting-models)
- [Factory Relationships](#factory-relationships)
    - [Has Many Relationships](#has-many-relationships)
    - [Belongs To Relationships](#belongs-to-relationships)
    - [Many to Many Relationships](#many-to-many-relationships)
    - [Recycling an Existing Model](#recycling-an-existing-model)
- [The Faker](#the-faker)

<a name="introduction"></a>
## Introduction

When testing your application or seeding your database, you may need to
insert a few records. Factories describe a model's default values, made
with a faker, so a test asks for "a user" and names only what matters to
it.

<a name="defining-model-factories"></a>
## Defining Model Factories

The starter's factories are in `database/factories`:

```v
module factories

import laravel.factory
import models

pub fn user() factory.Factory[models.User] {
	return factory.new(fn (fake &factory.Faker) models.User {
		return models.User{
			name:              fake.name()
			email:             fake.unique().email()
			email_verified_at: fake.now()
			password:          fake.password()
		}
	})
}
```

`fake.password()` is the hash of `password`, made once per faker.

<a name="factory-states"></a>
### Factory States

A state changes some of a model's values:

```v
pub fn unverified(_ &factory.Faker, mut user models.User) {
	user.email_verified_at = none
}

users := factories.user().state(factories.unverified).create_many(ctx, 3)!
```

<a name="sequences"></a>
### Sequences

`sequence` gives each model made its index:

```v
users := factories.user().sequence(fn (_ &factory.Faker, mut u models.User, i int) {
	u.name = if i % 2 == 0 { 'Admin' } else { 'Member' }
}).create_many(ctx, 10)!
```

<a name="factory-callbacks"></a>
### Factory Callbacks

```v
factories.user().after_making(fn (mut u models.User) {
	// ...
}).after_creating(fn (ctx context.Context, mut u models.User) ! {
	// ...
})
```

<a name="creating-models-using-factories"></a>
## Creating Models Using Factories

<a name="instantiating-models"></a>
### Instantiating Models

`make` builds a model without saving it:

```v
user := factories.user().make(ctx)
```

<a name="persisting-models"></a>
### Persisting Models

```v
user := factories.user().create(ctx)!
users := factories.user().create_many(ctx, 3)!
admin := factories.user().create_with(ctx, [fn (mut u models.User) {
	u.name = 'Abigail Otwell'
}])!
```

In tests, the client has shortcuts that fail the test on an error:

```v
user := client.create(factories.user())
users := client.create_many(3, factories.user())
```

<a name="factory-relationships"></a>
## Factory Relationships

Relationships are functions of the `factory` module, since a V method
can't take a type of its own.

<a name="has-many-relationships"></a>
### Has Many Relationships

```v
user := factory.has(factories.user(), 'posts', 3, factories.post()).create(ctx)!
```

`has_one` makes one related model, and `has_with` sets values on each.

<a name="belongs-to-relationships"></a>
### Belongs To Relationships

```v
posts := factory.for_model(factories.post(), 'user', user).create_many(ctx, 3)!
posts2 := factory.for_factory(factories.post(), 'user', factories.user()).create_many(ctx, 3)!
```

<a name="many-to-many-relationships"></a>
### Many to Many Relationships

```v
user := factory.attach(factories.user(), 'roles', [i64(1), 2]).create(ctx)!
```

<a name="recycling-an-existing-model"></a>
### Recycling an Existing Model

`recycle` uses existing models for the relationships it would otherwise
make:

```v
author := factories.user().create(ctx)!
posts := factory.recycle(factory.for_factory(factories.post(), 'user', factories.user()),
	[author]).create_many(ctx, 3)! // all three belong to author
```

<a name="the-faker"></a>
## The Faker

The faker makes realistic values: `name`, `first_name`, `last_name`,
`email`, `user_name`, `phone_number`, `company`, `street_address`,
`city`, `state`, `postal_code`, `country`, `url`, `word`, `words`,
`sentence`, `paragraph`, `number`, `decimal`, `boolean`, `uuid`, `ulid`,
`date_between`, `past`, `future`, `pick` and others. `unique()` returns a
faker that never repeats a value.

A seed gives the same values as the Go port's faker. Test clients share
one faker (`client.faker()`), and `db:seed` runs with one.
