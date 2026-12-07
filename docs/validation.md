# Validation

- [Introduction](#introduction)
- [Validation Quickstart](#validation-quickstart)
    - [Defining the Form](#defining-the-form)
    - [Writing the Validation Logic](#writing-the-validation-logic)
    - [Displaying the Validation Errors](#displaying-the-validation-errors)
    - [Repopulating Forms](#repopulating-forms)
    - [Validation Error Response Format](#validation-error-response-format)
- [Form Requests](#form-requests)
    - [Authorizing Form Requests](#authorizing-form-requests)
    - [Rules That Depend on the Request](#rules-that-depend-on-the-request)
    - [Named Error Bags](#named-error-bags)
- [Customizing Messages and Labels](#customizing-messages-and-labels)
- [Validating Without a Request](#validating-without-a-request)
- [Validating Nested Data and Lists](#validating-nested-data-and-lists)
- [Conditionally Adding Rules](#conditionally-adding-rules)
- [Validating Passwords](#validating-passwords)
- [Database Rules](#database-rules)
- [Validating Files](#validating-files)
- [Available Validation Rules](#available-validation-rules)
- [Custom Validation Rules](#custom-validation-rules)

<a name="introduction"></a>
## Introduction

Laravel for V validates input against rules on a struct's fields, with
Laravel's rules and its English messages. A form is a struct of the fields
it expects, with a `rules` method; the request binds its input into the
struct and checks it in one step.

<a name="validation-quickstart"></a>
## Validation Quickstart

<a name="defining-the-form"></a>
### Defining the Form

```v
import laravel.validation
import laravel.validation.rule

struct StorePost {
	title       string
	body        string
	publish_at  ?time.Time
}

fn (f &StorePost) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.title, rule.required, rule.max(255)),
		rule.field(&f.body, rule.required), rule.field_named('publish_at', rule.after_today))
}
```

`rule.field` ties rules to a field by its address, so a renamed field is a
compile error, not a silent gap. An option field, whose address V can't
take, is named with `rule.field_named`.

<a name="writing-the-validation-logic"></a>
### Writing the Validation Logic

```v
pub fn store(mut r web.Request) web.Response {
	form := r.validate[StorePost]() or { return web.fail(err) }
	// The post is valid...
	return web.redirect('/posts')
}
```

If validation fails, `validate` returns an `InputError`, and `web.fail`
answers with it: a browser goes back to the form with the errors and its
input flashed to the session, and a request that expects JSON gets a 422
with the errors.

Input that can't be read as its field's type is an error too: words in
an `int` field fail as "The quantity field must be a number."

<a name="displaying-the-validation-errors"></a>
### Displaying the Validation Errors

Views read the errors with `error('title')`, and `errors` holds every
field's messages (see [Views](views.md#forms-errors-and-old-input)):

```html
<label for="title">Post Title</label>
<input id="title" name="title" value="{{ old('title') }}">
{% if error('title') %}
    <div class="alert alert-danger">{{ error('title') }}</div>
{% endif %}
```

[Inertia](inertia.md) pages receive them in their `errors` prop.

<a name="repopulating-forms"></a>
### Repopulating Forms

The input of a failed form is flashed to the session, without password
fields, and views read it with `old('title')`. Keep a field out of old
input, such as a card number, with `Options.errors.dont_flash`.

<a name="validation-error-response-format"></a>
### Validation Error Response Format

A request that expects JSON gets Laravel's format:

```json
{
    "message": "The team name must be a string. (and 4 more errors)",
    "errors": {
        "team_name": [
            "The team name must be a string.",
            "The team name must be at least 1 characters."
        ],
        "authorization.role": [
            "The selected authorization.role is invalid."
        ]
    }
}
```

<a name="form-requests"></a>
## Form Requests

A form struct is Laravel's form request: it carries its rules, and may
also authorize the request and change its rules by the request.

<a name="authorizing-form-requests"></a>
### Authorizing Form Requests

A form with an `authorize` method is asked first; an error stops the
request before its input is bound, such as a 403:

```v
fn update_comment(comment models.Comment) auth.Ability[models.User] {
	return auth.ability[models.User](fn [comment] (_ context.Context, u models.User) ! {
		auth.allow(u.id == comment.user_id)!
	})
}

fn (f &UpdateComment) authorize(mut r web.Request) ! {
	comment := model.from_route[models.Comment](r, 'comment')!
	auth.authorize(r, update_comment(comment))!
}
```

<a name="rules-that-depend-on-the-request"></a>
### Rules That Depend on the Request

A form with a `request_rules` method is called after binding, in place of
`rules`, with the request in hand:

```v
fn (f &ProfileForm) request_rules(mut r web.Request) !validation.Rules {
	user := auth.user[models.User](r) or { return error('no user') }
	return validation.rules_for(f, rule.field(&f.email, rule.required, rule.email,
		rule.unique('users', 'email').ignore(user.id)))
}
```

Or fill in what the rules need before validating, with `validate_into`:

```v
mut form := ProfileForm{
	id: user.id
}
r.validate_into(mut form) or { return web.fail(err) }
```

<a name="named-error-bags"></a>
### Named Error Bags

When a page has several forms, put each one's errors in a bag of its own:

```v
form := r.validate_in[LoginForm]('login') or { return web.fail(err) }
```

and read them with `error('email', form='login')`.

<a name="customizing-messages-and-labels"></a>
## Customizing Messages and Labels

Messages name a field by its path in lowercase words (`last_name` reads
"last name"). Give a field a label, a rule a message, or the field a
message for input of the wrong type:

```v
struct RatePost {
	title string
	votes int
}

fn (f &RatePost) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.title, rule.required.message('Every post needs a title.'),
		rule.max(255)).label('headline'), rule.field(&f.votes, rule.min(1)).invalid('Votes are a whole number.'))
}
```

Messages may use `:attribute` and the rule's own placeholders, such as
`:max`.

<a name="validating-without-a-request"></a>
## Validating Without a Request

`validation.validate` checks a struct you have, such as in a command,
and returns the fields that failed:

```v
s := SignUp{
	email: 'taylor'
}
errs := validation.validate(ctx, &s, rule.field(&s.email, rule.required, rule.email),
	rule.field(&s.password, rule.required, rule.password.min(12)))!
if errs.has('email') {
	println(errs.messages('email'))
}
```

`Errors` keeps the fields in the struct's order; `to_map()` and
`to_json()` give them by path.

<a name="validating-nested-data-and-lists"></a>
## Validating Nested Data and Lists

A nested struct brings its own rules. A list's items are checked with
`rule.each`, and wildcard paths name them in messages
(`items.*.sku` reads as "items.0.sku"):

```v
struct OrderItem {
	sku      string
	quantity int
}

fn (i &OrderItem) rules() validation.Rules {
	return validation.rules_for(i, rule.field(&i.sku, rule.required), rule.field(&i.quantity,
		rule.min(1)))
}

struct PlaceOrder {
	items []OrderItem
	tags  []string
}

fn (f &PlaceOrder) rules() validation.Rules {
	return validation.rules_for(f, rule.field(&f.items, rule.required, rule.min(1)),
		rule.field(&f.tags, rule.each(rule.max(20))))
}
```

<a name="conditionally-adding-rules"></a>
## Conditionally Adding Rules

`rule.when` applies rules when a condition written in V holds:

```v
rule.field(&f.address, rule.when(f.delivery == 'ship', rule.required))
```

A field a request may leave out entirely, such as in a `PATCH`, is a
`validation.Sometimes[T]`: when the request leaves it out, none of its
rules run, `required` included.

```v
struct EditProfile {
	name validation.Sometimes[string]
	bio  validation.Sometimes[?string]
}
```

`rule.bail` stops a field's rules at its first failure.

<a name="validating-passwords"></a>
## Validating Passwords

`rule.password` checks a password's strength:

```v
rule.field(&f.password, rule.required, rule.confirmed, rule.password.min(12).mixed_case().numbers().symbols())
```

`confirmed` checks the field against `password_confirmation`, and the
`auth.current_password` rule against the logged-in user's password.

<a name="database-rules"></a>
## Database Rules

`unique` and `exists` query the request's database:

```v
rule.field(&f.email, rule.unique('users', 'email').ignore(user.id))
rule.field(&f.team_id, rule.exists('teams', 'id').where('archived', false))
```

`ignore_case`, `where` and `where_group` narrow them.

<a name="validating-files"></a>
## Validating Files

```v
struct UploadPhoto {
	photo ?&web.Upload
}

fn (f &UploadPhoto) rules() validation.Rules {
	return validation.rules_for(f, rule.field_named('photo', rule.required, rule.image,
		rule.max(10 * 1024)))
}
```

`image`, `mimes('jpg', 'png')` and `extensions` judge a file by its bytes,
read by a port of the mimetype library the Go port uses; `max` and `min`
count kilobytes.

<a name="available-validation-rules"></a>
## Available Validation Rules

Every rule of the Go port is in `laravel.validation.rule`, with Laravel's
messages:

| Kind | Rules |
| --- | --- |
| Presence | `required`, `filled`, `present`, `missing`, `prohibited`, `accepted`, `declined` |
| Text | `text` (Laravel's `string`), `alpha`, `alpha_dash`, `alpha_num`, `ascii`, `lowercase`, `uppercase`, `starts_with`, `ends_with`, `doesnt_start_with`, `doesnt_end_with`, `contains`, `doesnt_contain`, `regex`, `not_regex`, `confirmed`, `same`, `different` |
| Choices | `one_of` (Laravel's `in`), `not_one_of`, `boolean` |
| Numbers | `numeric`, `integer`, `decimal`, `decimal_between`, `digits`, `digits_between`, `min_digits`, `max_digits`, `multiple_of`, `gt`, `gte`, `lt`, `lte` |
| Sizes | `min`, `max`, `between`, `size` (characters, items, a number's value or a file's kilobytes) |
| Dates | `date`, `date_time`, `date_format`, `date_equals`, `before`, `before_or_equal`, `after`, `after_or_equal`, `before_today`, `after_today`, `today_or_before`, `today_or_after`, `timezone` |
| Formats | `email`, `url`, `url_schemes`, `ip`, `ipv4`, `ipv6`, `mac_address`, `uuid`, `uuid_version`, `ulid`, `json`, `hex_color`, `base64` |
| Lists and maps | `list`, `distinct`, `each`, `allowed_keys`, `required_keys` |
| Files | `file`, `image`, `mimes`, `extensions` |
| Database | `unique`, `exists` |
| Others | `password`, `when`, `bail`, `func`, `message` |

`date_format` takes Go time layouts (`'02/01/2006'`), and `regex` Go's
RE2 syntax, which runs in linear time.

<a name="custom-validation-rules"></a>
## Custom Validation Rules

A closure becomes a rule with `rule.func`:

```v
rule.field(&f.username, rule.func(fn (ctx context.Context, field validation.Field) ! {
	if field.str() == 'admin' {
		return field.fail('The :attribute is reserved.')
	}
}))
```

A rule you reuse is a type with a `validate` method:

```v
struct Uppercase {}

fn (u Uppercase) validate(ctx context.Context, f validation.Field) ! {
	if f.str() != f.str().to_upper() {
		return f.fail('The :attribute must be uppercase.')
	}
}
```

Return `f.fail(message)` for a failure; any other error means the rule
couldn't decide, such as a failed query, and is a server error.
