module routing

import laravel.broadcast
import laravel.foundation
import laravel.log
import laravel.validation
import laravel.web

// Channels registers the callbacks that authorize subscriptions to
// private and presence broadcast channels:
//
//	pub fn channels(mut channel routing.Channels) {
//		channel.private('orders.{order}', orders.authorize)
//		channel.presence('teams.{team}', teams.join)
//	}
//
// When the application sets Routes.channels, Laravel mounts authorize at
// POST /broadcasting/auth with the web middleware. To serve it at another
// path or with other middleware, register authorize on a Router.
//
// Patterns leave out the "private-" or "presence-" prefix. Each
// {parameter} matches one non-empty dot-separated segment, which
// r.path_value reads. Matching is case-sensitive and stops at the first
// pattern that matches, so a refusal doesn't fall through to later
// patterns. Subscriptions to channels that no pattern matches, and to
// encrypted channels, are refused with 403 Forbidden.
@[heap]
pub struct Channels {
mut:
	routes     []ChannelRoute
	connection string
}

// Admission is a callback's answer: whether it allows the subscription,
// and a presence channel's member.
struct Admission {
	member  ?broadcast.Member
	allowed bool
}

struct ChannelRoute {
	kind      broadcast.Kind
	pattern   string
	parts     []string
	authorize fn (mut r web.Request) !Admission = unsafe { nil }
}

// new_channels returns an empty set of channel callbacks.
pub fn new_channels() &Channels {
	return &Channels{}
}

// Unauthenticated marks a guest that private or presence refuses before
// its callback runs.
struct Unauthenticated {
	Error
}

fn (e Unauthenticated) msg() string {
	return 'unauthenticated'
}

// private registers the callback that authorizes subscriptions to the
// private channels that pattern, such as 'orders.{order}', matches. A
// guest is refused with 403 Forbidden before it runs, so it always gets
// the user. Returning true allows the subscription:
//
//	channel.private('orders.{order}', fn (mut r web.Request, user &models.User) !bool {
//		order := model.find[models.Order](r.ctx, r.path_int('order')!)!
//		return order.user_id == user.id
//	})
//
// An error fails the request, except that a 401, 403 or 404 (such as a
// guest or a missing row) refuses the subscription with 403 Forbidden. It
// panics when pattern is invalid or registered already.
pub fn (mut c Channels) private[U](pattern string, authorize fn (mut r web.Request, user &U) !bool) {
	c.add(.private, pattern, fn [authorize] [U](mut r web.Request) !Admission {
		user := request_user[U](r)!
		return Admission{
			allowed: authorize(mut r, user)!
		}
	})
}

// presence registers the callback that authorizes subscriptions to the
// presence channels that pattern matches. A guest is refused with 403
// Forbidden before it runs. It returns the member the channel's other
// subscribers see, or a Member without an id to refuse the subscription,
// where the Go port's returns nil:
//
//	channel.presence('teams.{team}', fn (mut r web.Request, user &models.User) !broadcast.Member {
//		if user.team_id.str() != r.path_value('team') {
//			return broadcast.Member{}
//		}
//		return broadcast.Member{id: user.id.str(), info: jsontext.value({'name': user.name})}
//	})
//
// Its errors and panics are private's.
pub fn (mut c Channels) presence[U](pattern string, join fn (mut r web.Request, user &U) !broadcast.Member) {
	c.add(.presence, pattern, fn [join] [U](mut r web.Request) !Admission {
		user := request_user[U](r)!
		return admitting(join(mut r, user)!)
	})
}

// admitting allows a member with an id; one without refuses.
fn admitting(member broadcast.Member) Admission {
	if member.id == '' {
		return Admission{}
	}
	return Admission{
		member:  member
		allowed: true
	}
}

// private_request registers a callback for private channels that doesn't
// look up a typed user, for packages that don't know the application's
// user type, or channels that a signed token opens in place of a
// session's user. The callback refuses whoever it should.
pub fn (mut c Channels) private_request(pattern string, authorize fn (mut r web.Request) !bool) {
	c.add(.private, pattern, fn [authorize] (mut r web.Request) !Admission {
		return Admission{
			allowed: authorize(mut r)!
		}
	})
}

// presence_request registers a callback for presence channels that
// doesn't look up a typed user, as private_request does for private
// channels.
pub fn (mut c Channels) presence_request(pattern string, join fn (mut r web.Request) !broadcast.Member) {
	c.add(.presence, pattern, fn [join] (mut r web.Request) !Admission {
		return admitting(join(mut r)!)
	})
}

// request_user is the request's signed-in user, or Unauthenticated for a
// guest.
fn request_user[U](r &web.Request) !&U {
	current := foundation.current_user(r.ctx) or {
		return error('web: ${r.method} ${r.path} has no authentication for ${typeof[U]().name}: add auth.session[${typeof[U]().name}]() to the web middleware, after StartSession')
	}
	if isnil(current.ptr) {
		return Unauthenticated{}
	}
	if current.type_name != typeof[U]().name {
		return error('web: ${r.method} ${r.path} logs in ${current.type_name}, not ${typeof[U]().name}')
	}
	return unsafe { &U(current.ptr) }
}

// via signs grants with the broadcast connection called name, in place of
// the default one.
pub fn (mut c Channels) via(name string) {
	c.connection = name
}

// is_empty reports whether no channel is registered.
pub fn (c &Channels) is_empty() bool {
	return c.routes.len == 0
}

fn (mut c Channels) add(kind broadcast.Kind, pattern string, authorize fn (mut r web.Request) !Admission) {
	for route in c.routes {
		if route.kind == kind && route.pattern == pattern {
			panic('routing: the broadcast channel ${pattern} is registered twice')
		}
	}
	check_pattern(pattern) or { panic(err.msg()) }
	c.routes << ChannelRoute{
		kind:      kind
		pattern:   pattern
		parts:     pattern.split('.')
		authorize: authorize
	}
}

// check_pattern fails when a channel pattern isn't a channel name with
// {parameters}, each named once.
fn check_pattern(pattern string) ! {
	mut seen := map[string]bool{}
	for part in pattern.split('.') {
		if !part.starts_with('{') {
			broadcast.public(part).validate() or {
				return error("routing: the broadcast channel ${pattern} isn't a channel name with {parameters}")
			}
			continue
		}
		name := part[1..].trim_string_right('}')
		if !part.ends_with('}') || !is_name(name) || seen[name] {
			return error('routing: the broadcast channel ${pattern} has an invalid or repeated parameter ${part}')
		}
		seen[name] = true
	}
}

// authorize answers a browser's request to subscribe to a broadcast
// channel, reading channel_name and socket_id from the form or JSON body.
// It answers with the signed grant as JSON, 403 Forbidden when the
// subscription is refused, or 400 Bad Request when the request is
// malformed.
//
// Its answers are Cache-Control: no-store, private, and it reflashes the
// session's flash data, so authorizing in the background doesn't use it
// up.
pub fn (c &Channels) authorize(mut r web.Request) web.Response {
	return c.answer(mut r).with_header('Cache-Control', 'no-store, private')
}

fn (c &Channels) answer(mut r web.Request) web.Response {
	if r.has_session() {
		mut s := r.session()
		s.reflash()
	}
	fields := r.fields()
	socket, has_socket := text_field(fields, 'socket_id') or { return requires('socket_id') }
	wire, has_channel := text_field(fields, 'channel_name') or { return requires('channel_name') }
	if !has_socket {
		return requires('socket_id')
	}
	broadcast.validate_socket(socket) or { return web.fail(err) }
	if !has_channel {
		return requires('channel_name')
	}

	channel := if wire.starts_with('private-') && !wire['private-'.len..].starts_with('encrypted-') {
		broadcast.private(wire['private-'.len..])
	} else if wire.starts_with('presence-') {
		broadcast.presence(wire['presence-'.len..])
	} else {
		return refuse(r, log.level_warn, wire, 'only private and presence channels need authorization')
	}
	channel.validate() or { return web.abort_with(400, 'Invalid broadcast channel name.') }

	route, captures := c.matching(channel) or {
		kind := wire.all_before('-')
		return refuse(r, log.level_warn, wire, 'no ${kind} channel in Routes.channels matches it')
	}
	for name, value in captures {
		r.set_path_value(name, value)
	}
	admission := route.authorize(mut r) or {
		if err is Unauthenticated {
			return refuse(r, log.level_info, wire, "the visitor isn't signed in")
		}
		return refused(r, log.level_info, wire, error_with_cause("the channel's callback refused it: ${err.msg()}",
			err))
	}
	if !admission.allowed {
		return refuse(r, log.level_info, wire, "the channel's callback refused the user")
	}

	mut broadcaster := broadcast.from(r.ctx)
	if c.connection != '' {
		broadcaster = broadcaster.via(c.connection)
	}
	grant := broadcaster.authorize(socket, channel, admission.member) or {
		return refused(r, log.level_warn, wire, err)
	}
	return web.Response{
		body: grant.json()
	}.with_header('Content-Type', 'application/json')
}

// CallbackError is a channel callback's error, with the reason the log
// gives, keeping its status.
struct CallbackError {
	Error
	message string
	cause   IError
}

fn (e CallbackError) msg() string {
	return e.message
}

fn (e CallbackError) code() int {
	return e.cause.code()
}

fn (e CallbackError) unwrap() IError {
	return e.cause
}

fn error_with_cause(message string, cause IError) IError {
	return CallbackError{
		message: message
		cause:   cause
	}
}

// text_field returns a string field, and whether the body has it. It
// fails when the field isn't a string.
fn text_field(fields map[string]validation.Value, name string) ?(string, bool) {
	value := fields[name] or { return '', false }
	if value is string {
		return value, true
	}
	return none
}

// requires is the answer to a request without the field.
fn requires(field string) web.Response {
	return web.abort_with(400, 'Broadcast authorization requires a `${field}` string.')
}

// refused is the answer to a callback's or a grant's error. One that
// stands for a 401, 403 or 404, such as a guest, a channel parameter with
// no row, or a connection that can't sign grants, refuses the
// subscription, and the log says why at level. Any other error fails the
// request.
fn refused(r &web.Request, level log.Level, channel string, err IError) web.Response {
	if web.status_of(err) in [401, 403, 404] {
		return refuse(r, level, channel, err.msg())
	}
	cause := if err is CallbackError { err.cause } else { err }
	return web.fail(cause)
}

// refuse logs why the subscription to channel was refused, and answers
// with a 403, which tells the browser nothing more.
fn refuse(r &web.Request, level log.Level, channel string, reason string) web.Response {
	log.from(r.ctx).in_package('laravel/routing').log(r.ctx, level, 'broadcast subscription refused', log.attr('channel',
		channel), log.attr('reason', reason))
	return web.abort(403)
}

// matching returns the first route of the channel's kind that its name
// matches, with the parameters it captures.
fn (c &Channels) matching(channel broadcast.Channel) ?(ChannelRoute, map[string]string) {
	values := channel.name().split('.')
	for route in c.routes {
		if route.kind != channel.kind() || route.parts.len != values.len {
			continue
		}
		if captures := route.captures(values) {
			return route, captures
		}
	}
	return none
}

fn (route ChannelRoute) captures(values []string) ?map[string]string {
	mut captures := map[string]string{}
	for i, part in route.parts {
		value := values[i]
		if value == '' {
			return none
		}
		if part.starts_with('{') {
			captures[part[1..part.len - 1]] = value
		} else if part != value {
			return none
		}
	}
	return captures
}
