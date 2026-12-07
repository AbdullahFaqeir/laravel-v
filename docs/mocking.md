# Mocking

- [Introduction](#introduction)
- [Swapping Services](#swapping-services)
- [The Fakes](#the-fakes)
    - [Events](#events)
    - [Queues](#queues)
    - [Mail](#mail)
    - [Notifications](#notifications)
    - [HTTP Requests](#http-requests)
    - [Processes](#processes)
    - [Broadcasts](#broadcasts)
    - [Texts and Slack](#texts-and-slack)
    - [Storage](#storage)
    - [Feature Flags](#feature-flags)
    - [Social Login](#social-login)
    - [Workflows](#workflows)
- [Interacting With Time](#interacting-with-time)

<a name="introduction"></a>
## Introduction

When testing your application, you may wish to "fake" parts of it so
they don't actually run during a test. Every part of Laravel for V that
reaches the outside world has a fake that records what the application
did, with assertions to check it. A fake is installed on the
application a test client built, so parallel tests don't see each
other's.

A fake's failed assertion panics, as V's tests stop at a failure.
`report_to` gives a fake a function to call instead.

<a name="swapping-services"></a>
## Swapping Services

Replace a service of your own with a fake through the container:

```v
stripe := client.swap(billing.fake_stripe())
client.swap_as[billing.Geocoder](FakeGeocoder{})
```

See [Service Container](container.md#swapping-services-in-tests).

<a name="the-fakes"></a>
## The Fakes

<a name="events"></a>
### Events

```v
fake := eventtest.new(client.context(), eventtest.Options{})
// ...
fake.assert_dispatched[events.OrderShipped]()
```

See [Events](events.md#testing).

<a name="queues"></a>
### Queues

```v
fake := queuetest.new(client.context())
// ...
fake.assert_pushed[jobs.ProcessPodcast]()
```

See [Queues](queues.md#testing).

<a name="mail"></a>
### Mail

```v
mails := mailtest.new(client.context())
// ...
mails.assert_sent[OrderShipped]()
```

See [Mail](mail.md#testing).

<a name="notifications"></a>
### Notifications

```v
notifications := notificationtest.new(client.context())
// ...
notifications.assert_sent_to[InvoicePaid, models.User](user)
```

<a name="http-requests"></a>
### HTTP Requests

```v
mut http := httpclienttest.new(client.context())
http.respond('github.com/*', httpclienttest.json({
	'login': 'taylorotwell'
})).prevent_stray_requests()
```

See [HTTP Client](http-client.md#testing).

<a name="processes"></a>
### Processes

```v
mut processes := processtest.new(client.context())
processes.respond('git *', processtest.Result{})
```

<a name="broadcasts"></a>
### Broadcasts

```v
broadcasts := broadcasttest.new(client.context())
// ...
broadcasts.assert_broadcasted[OrderShipmentStatusUpdated]()
```

<a name="texts-and-slack"></a>
### Texts and Slack

`smstest.new(client.context())` records texts sent and queued, and
`slacktest.new(client.context())` records Slack posts and the responses
of actions.

<a name="storage"></a>
### Storage

`Setup.fake_disks` replaces disks with temporary local ones, and
`client.disk(name)` asserts on them. See
[File Storage](filesystem.md#testing).

<a name="feature-flags"></a>
### Feature Flags

```v
feature.fake(client.context(), features.new_api, true)
```

<a name="social-login"></a>
### Social Login

```v
client.fake_social('github', social.Profile{
	id:    '1'
	email: 'taylor@example.com'
}).get('/auth/github/callback').assert_redirect('/dashboard')
```

`fake_social_denied` fakes a login the user cancelled.

<a name="workflows"></a>
### Workflows

`workflowtest.new` fakes workflow starts, and `workflowtest.start`
drives a run step by step. See [Workflows](workflows.md#testing).

<a name="interacting-with-time"></a>
## Interacting With Time

The application's clock can be stopped and moved:

```v
client.freeze()
client.travel(5 * time.minute)
client.travel_to(time.parse('2026-01-01 00:00:00')!)
client.travel_back()
```

`date.now`, the database's date conditions, signed URL expiry, cache
lifetimes and rate limits all read it.
