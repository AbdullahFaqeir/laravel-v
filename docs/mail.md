# Mail

- [Introduction](#introduction)
    - [Configuration](#configuration)
    - [Driver Prerequisites](#driver-prerequisites)
    - [Failover Configuration](#failover-configuration)
- [Writing Mailables](#writing-mailables)
    - [Configuring the Sender](#configuring-the-sender)
    - [Configuring the View](#configuring-the-view)
    - [View Data](#view-data)
    - [Attachments](#attachments)
    - [Headers and Tags](#headers-and-tags)
- [Laravel's Mail Layout](#laravels-mail-layout)
- [Sending Mail](#sending-mail)
    - [Queueing Mail](#queueing-mail)
- [Rendering Mailables](#rendering-mailables)
- [Custom Transports](#custom-transports)
- [Testing](#testing)

<a name="introduction"></a>
## Introduction

Sending email doesn't have to be complicated. `laravel.mail` sends
email through Resend, Amazon SES, or a mailer of your own, with Jinja
views for its bodies and Laravel's mail layout and components.

<a name="configuration"></a>
### Configuration

| Variable | Default | What it sets |
| --- | --- | --- |
| `MAIL_MAILER` | `log` | `log`, `resend`, `ses`, `failover`, or a mailer you register |
| `MAIL_FROM_ADDRESS` | `hello@example.com` | The sender of email that names none |
| `MAIL_FROM_NAME` | `APP_NAME` | The sender's name |
| `MAIL_LOGO_URL` | | A logo for the layout's header |
| `MAIL_QUEUE_CONNECTION`, `MAIL_QUEUE` | | Where queued email goes |

The `log` mailer writes each email to the log, for development.

<a name="driver-prerequisites"></a>
### Driver Prerequisites

- **Resend**: set `RESEND_API_KEY`.
- **SES**: uses Amazon SES's v2 API, signed with the AWS keys or the SDKs'
  credential chain, in `AWS_DEFAULT_REGION`. `SES_CONFIGURATION_SET`
  names a configuration set, and `AWS_ENDPOINT_URL_SESV2` another
  endpoint.

Both send with the application's [HTTP client](http-client.md), so
`httpclienttest` fakes answer them in tests.

<a name="failover-configuration"></a>
### Failover Configuration

`MAIL_MAILER=failover` tries Resend, then SES (or the mailers
`config.mail.failover` lists), until one sends.

<a name="writing-mailables"></a>
## Writing Mailables

A mailable is anything with a `build()` method that returns a
`mail.Message`:

```v
struct OrderShipped {
	order models.Order
}

fn (m OrderShipped) build() mail.Message {
	return mail.Message{
		subject: 'Your order has shipped'
		view:    'mails.order-shipped'
		data:    mail.data(m.order)
	}
}
```

A `mail.Message` is a mailable itself, for an email you build in place.

<a name="configuring-the-sender"></a>
### Configuring the Sender

```v
mail.Message{
	from:     mail.addr('jeffrey@example.com', 'Jeffrey Way')
	reply_to: [mail.addr('support@example.com')]
	subject:  'Order Shipped'
}
```

<a name="configuring-the-view"></a>
### Configuring the View

`view` renders the HTML body. The text body is rendered from the same
view with `mail_text` true, and turned into plain text: paragraphs, links
as `text: url`, underlined headings, lists and tables as rows. `text`, or a
`text_view` rendered without escaping, replaces it. `html` gives the HTML
body as it is.

<a name="view-data"></a>
### View Data

`mail.data(value)` makes a struct or map the view's data:

```html
{# resources/views/mails/order-shipped.html #}
{% extends "laravel::mail.message" %}

{% block content %}
    <p>Your order #{{ id }} is on its way.</p>
    <p>Price: {{ total }}</p>
{% endblock %}
```

Mail views never see the request they're sent from, so `url` and `route`
use `APP_URL`, and a helper that needs the session fails with a message
saying to leave it out.

<a name="attachments"></a>
### Attachments

```v
mail.Message{
	subject:     'Your invoice'
	view:        'mails.invoice'
	attachments: [
		mail.attach_file('/srv/invoices/42.pdf'),
		mail.attach_data(csv.bytes(), 'orders.csv'),
		mail.attach_disk('s3', 'invoices/42.pdf'),
	]
}
```

`attach_upload` attaches a request's upload, `attach_url` a file
downloaded when the email is sent, and `inline` holds images the HTML
shows with `cid:`. Attachments may add up to 25 MiB.

<a name="headers-and-tags"></a>
### Headers and Tags

`headers` adds headers, `tags` tags the email for the provider, and
`options` carries a transport's own options, such as `resend.Template`.

<a name="laravels-mail-layout"></a>
## Laravel's Mail Layout

Extend `laravel::mail.message` for Laravel's responsive layout, and
import `laravel::mail.components` for its components:

```html
{% extends "laravel::mail.message" %}
{% import "laravel::mail.components" as mail %}

{% block content %}
    <h1>Invoice paid</h1>
    {{ mail.button("View invoice", url) }}
    {% call mail.panel() %}Thanks for your business.{% endcall %}
{% endblock %}
```

The components are `button`, `panel`, `table`, `subcopy`, `header` and
`footer`. Replace any of Laravel's mail views with your own file in
`resources/views/vendor/laravel/`; `vendor:publish laravel` copies them
there to start from.

<a name="sending-mail"></a>
## Sending Mail

```v
mail.to(customer).send(r, OrderShipped{
	order: order
})!

mail.to(customer).cc(mail.addr('sales@acme.test')).bcc(mail.addr('audit@acme.test')).send(r,
	OrderShipped{
	order: order
})!

mail.use('ses').to(customer).send(r, OrderShipped{
	order: order
})!
```

A recipient is anything with a `mail_address()` method, as the starter's
`models.User` has, or a `mail.Address` from `mail.addr`. Addresses,
headers and attachments are checked before any transport runs, and
international domains are sent in ASCII.

<a name="queueing-mail"></a>
### Queueing Mail

`queue` renders the email now and queues it, encrypted with `APP_KEY`, for
a worker to send:

```v
mail.to(customer).queue(r, OrderShipped{
	order: order
})!
mail.to(customer).on_queue('emails').delay(10 * time.minute).queue(r, OrderShipped{
	order: order
})!
```

A provider's permanent refusal fails the job for good; other errors
retry.

<a name="rendering-mailables"></a>
## Rendering Mailables

`render` returns the email without sending it, with its subject, bodies
and attachments; `email.mime(ctx)` writes it as an RFC 5322 message:

```v
email := mail.to(customer).render(r, OrderShipped{
	order: order
})!
println(email.html)
```

<a name="custom-transports"></a>
## Custom Transports

A transport sends an email:

```v
struct PostmarkTransport {}

fn (t PostmarkTransport) send(ctx context.Context, email &mail.Email) ! {
	// Call Postmark's API...
}
```

Register it by name for `MAIL_MAILER` to pick:

```v
laravel.Options{
	mailers: {
		'postmark': mail.Transport(PostmarkTransport{})
	}
}
```

<a name="testing"></a>
## Testing

`mailtest.new` records email in place of sending it:

```v
fn test_orders_can_be_shipped() {
	client := tests.new(laraveltest.Setup{})
	mails := mailtest.new(client.context())

	client.post('/orders/1/ship', {})

	mails.assert_sent[OrderShipped]()
	mails.assert_sent_matching[OrderShipped](fn (m OrderShipped, email &mail.Email) bool {
		return m.order.id == 1
	})
	mails.assert_not_sent[OrderFailed]()
}
```

`assert_sent_times`, `assert_nothing_sent`, `assert_queued` and
`sent[M]()` check the rest.
