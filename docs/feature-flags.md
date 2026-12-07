# Feature Flags

- [Introduction](#introduction)
- [Configuration](#configuration)
- [Defining Features](#defining-features)
    - [Scopes](#scopes)
    - [Application-Wide Features](#application-wide-features)
    - [Guests](#guests)
    - [Rich Feature Values](#rich-feature-values)
- [Checking Features](#checking-features)
    - [Middleware](#middleware)
    - [In Views](#in-views)
- [Updating Values](#updating-values)
- [Eager Loading](#eager-loading)
- [Purging Features](#purging-features)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

`laravel.feature` is a feature flag library in the shape of Laravel
Pennant: roll out new features incrementally, A/B test interface designs,
or complement a trunk-based development strategy.

<a name="configuration"></a>
## Configuration

`FEATURE_STORE` picks where values are kept: `database` (the `features`
table) or `memory`. Make the table in a migration:

```v
fn create_features_table(ctx context.Context) ! {
	feature.create_table(ctx)!
}
```

<a name="defining-features"></a>
## Defining Features

`define` makes a flag whose function decides its first value for a
scope; the store keeps that value, and later checks read it back:

```v
module features

import context
import laravel.feature
import laravel.lottery
import models

pub const new_api = feature.define[&models.User, bool]('new_api', fn (ctx context.Context, user &models.User) !bool {
	return user.email.ends_with('@laravel.com') || lottery.odds(1, 100).draw(ctx)
})
```

List the flags in the `features` option, so they can be checked and
`feature:purge --except-defined` knows them:

```v
laravel.Options{
	features: [feature.Definition(features.new_api), features.purchase_button]
}
```

<a name="scopes"></a>
### Scopes

A feature is decided for a scope, such as a user or a team. A scope type
names its key in the store with a `feature_scope` method, which must stay
the same across deploys; `feature.key_of` makes one from a short kind and
an ID:

```v
pub fn (u &User) feature_scope() string {
	return feature.key_of('User', u.id)
}
```

<a name="application-wide-features"></a>
### Application-Wide Features

A flag of the scope `feature.Global` has one value for the application:

```v
pub const maintenance_banner = feature.define[feature.Global, bool]('maintenance_banner',
	fn (_ context.Context, _ feature.Global) !bool {
	return false
})

if feature.active(r, features.maintenance_banner)! {
	// ...
}
```

<a name="guests"></a>
### Guests

A `nil` reference is a guest, who has a feature only when the flag is
marked `for_guests()`; `with_before` hooks decide without the store.

<a name="rich-feature-values"></a>
### Rich Feature Values

A value is a bool or anything JSON carries, and its zero value is
inactive:

```v
pub const purchase_button = feature.define[&models.User, string]('purchase_button', fn (_ context.Context, _ &models.User) !string {
	return ['blue-sapphire', 'seafoam-green', 'tart-orange'][rand.intn(3) or { 0 }]
})

color := feature.of(user).value(r, features.purchase_button)!
```

<a name="checking-features"></a>
## Checking Features

```v
user := auth.user[models.User](r) or { return web.abort(401) }
if feature.of(&user).active(r, features.new_api)! {
	// ...
}
```

Each request, job, command and test remembers what it read, so checking
a feature twice reaches the store once.

<a name="middleware"></a>
### Middleware

`middleware.require_feature` answers 400 when a feature is inactive for
the logged-in user:

```v
mut beta := route.middleware(web.Middleware(middleware.require_feature(features.new_api)))
beta.get('/api/servers', servers.index)
```

`for_scope` checks another scope, and `or_else` answers in its own way.

<a name="in-views"></a>
### In Views

```html
{% if feature('new_api') %}
    ...
{% endif %}
```

`feature(name)` reads the application's value, or the logged-in user's.

<a name="updating-values"></a>
## Updating Values

```v
feature.of(user).activate(r, features.new_api)!
feature.of(user).deactivate(r, features.new_api)!
feature.of(user).activate_with(r, features.purchase_button, 'seafoam-green')!
feature.activate(r, features.maintenance_banner)!
```

`forget` removes a stored value so the flag decides again, and
`for_everyone()` changes every stored one.

<a name="eager-loading"></a>
## Eager Loading

```v
feature.load(r, features.new_api, users)!
```

<a name="purging-features"></a>
## Purging Features

```sh
v run . feature:purge                      # every stored value
v run . feature:purge new_api
v run . feature:purge --except=new_api
v run . feature:purge --except-defined     # values of flags no longer defined
```

<a name="testing"></a>
## Testing

```v
feature.fake(client.context(), features.new_api, true)
feature.fake_using(client.context(), features.purchase_button, fn (user &models.User) string {
	return 'blue-sapphire'
})
```
