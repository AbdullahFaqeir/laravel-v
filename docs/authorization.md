# Authorization

- [Introduction](#introduction)
- [Abilities](#abilities)
    - [Writing Abilities](#writing-abilities)
    - [Guest Users](#guest-users)
    - [Ability Responses](#ability-responses)
- [Authorizing Actions](#authorizing-actions)
    - [In Handlers](#in-handlers)
    - [In Form Requests](#in-form-requests)
    - [For Another User](#for-another-user)
- [In Views and Inertia Pages](#in-views-and-inertia-pages)

<a name="introduction"></a>
## Introduction

In addition to [authentication](authentication.md), Laravel for V
provides a simple way to authorize user actions against a given
resource. An *ability* decides whether a user may do something, such as
update a post. Abilities play the part of Laravel's gates and policies:
group a model's abilities in a module and you have its policy.

<a name="abilities"></a>
## Abilities

<a name="writing-abilities"></a>
### Writing Abilities

An ability is made by `auth.ability`, from a function that returns nothing
to allow the action, a denial to refuse it, or another error, such as a
failed query, to fail the request:

```v
module abilities

import context
import laravel.auth
import models

pub fn update_post(post models.Post) auth.Ability[models.User] {
	return auth.ability[models.User](fn [post] (_ context.Context, user models.User) ! {
		if user.id != post.user_id {
			return auth.deny('You do not own this post.')
		}
	})
}

pub fn create_post() auth.Ability[models.User] {
	return auth.ability[models.User](fn (_ context.Context, user models.User) ! {
		auth.allow(user.email_verified_at != none)!
	})
}
```

`auth.allow(bool)` turns a condition into a decision.

<a name="guest-users"></a>
### Guest Users

`ability` denies guests without asking. `guest_ability` also asks for
guests, with `none` for the user:

```v
pub fn view_post(post models.Post) auth.Ability[models.User] {
	return auth.guest_ability[models.User](fn [post] (_ context.Context, user ?models.User) ! {
		if post.published {
			return
		}
		u := user or { return auth.deny_as_not_found() }
		auth.allow(u.id == post.user_id)!
	})
}
```

<a name="ability-responses"></a>
### Ability Responses

A denial is a 403 with "This action is unauthorized." by default:

| Denial | Answers |
| --- | --- |
| `auth.allow(false)` | 403, "This action is unauthorized." |
| `auth.deny('message')` | 403 with your message |
| `auth.deny_as_not_found()` | 404, so a visitor can't tell the record exists |
| `auth.deny_with_status(402)` | Another status |

<a name="authorizing-actions"></a>
## Authorizing Actions

<a name="in-handlers"></a>
### In Handlers

`authorize` checks an ability for the logged-in user, and fails with the
denial:

```v
pub fn update(mut r web.Request) web.Response {
	post := model.from_route[models.Post](r, 'post') or { return web.fail(err) }
	auth.authorize(r, abilities.update_post(post)) or { return web.fail(err) }
	// Update the post...
	return web.redirect('/posts')
}
```

`can` answers whether the user may, without failing:

```v
if auth.can(r, abilities.update_post(post))! {
	// ...
}
```

<a name="in-form-requests"></a>
### In Form Requests

A form's `authorize` method runs before its input is bound or validated
(see [Validation](validation.md#authorizing-form-requests)):

```v
fn (f &UpdatePost) authorize(mut r web.Request) ! {
	post := model.from_route[models.Post](r, 'post')!
	auth.authorize(r, abilities.update_post(post))!
}
```

<a name="for-another-user"></a>
### For Another User

`allows` and `authorize_for` check an ability for a user you name, or
`none` for a guest, without reading one from the context:

```v
if auth.allows(r, ?models.User(author), abilities.update_post(post))! {
	// ...
}
```

<a name="in-views-and-inertia-pages"></a>
## In Views and Inertia Pages

Decide in the handler and pass the answer as data, so the page shows only
what the user may do:

```v
return inertia.render('Posts/Show', {
	'post':    inertia.value(post)
	'canEdit': inertia.Value(auth.can(r, abilities.update_post(post)) or { false })
})
```
