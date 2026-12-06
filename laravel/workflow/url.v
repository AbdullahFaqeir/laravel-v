module workflow

import context
import net.urllib
import time
import x.json2
import laravel.jinja
import laravel.routing
import laravel.urls
import laravel.web

// route_name is the name of the built-in resume route mounted at
// /_workflow/resume by routes.
pub const route_name = 'workflow.resume'

const resume_path = '/_workflow/resume'
const token_param = 'workflow_token'
const value_param = 'workflow_value'

// UrlConfig configures a signed URL made by resume_url or webhook_url.
@[params]
pub struct UrlConfig {
pub:
	// expires makes the URL stop working after this long, or never when
	// 0.
	expires time.Duration
	// expires_at makes the URL stop working at this time, or never when
	// it's the zero time.
	expires_at time.Time
	// through targets a named application route instead of the default
	// /_workflow/resume endpoint, with route parameters as urls.route
	// takes them. The target handler calls accept to verify the signature
	// and resume the run after the route's middleware (such as
	// authentication) runs.
	through string
	params  urls.Params
}

// resume_url creates a signed URL that resumes the run that owns token
// with value when requested with GET or POST, such as an approval link in
// an email:
//
//	link := workflow.resume_url(ctx, decision(o.expense_id), Decision.approved, expires: 3 * 24 * time.hour)!
//
// resume_url is pure and records nothing in the journal, so re-running a
// step that builds a URL is safe. The built-in route responds with 202
// Accepted, or with 404 Not Found when no unfinished run owns the token,
// so a webhook sender retries. Because the signature proves only that
// your application issued the URL and not who opened it, anyone with the
// link (including email link scanners) can trigger it. For sensitive
// actions, pass through pointing at an authenticated route, or link to a
// page whose form submits to resume.
pub fn resume_url[T](ctx context.Context, t Token[T], value T, config UrlConfig) !string {
	return sign_url(ctx, t.name, json2.encode(value), config)
}

// webhook_url creates a signed URL that resumes the run that owns token
// using the JSON body that an external service POSTs to it:
//
//	callback := workflow.webhook_url(ctx, scan(o.expense_id))!
//
// An empty body resumes the run with JSON null, while invalid JSON
// returns 400 without resuming anything. The run decodes the body as T,
// failing if decoding fails. Because anyone with the URL can post any
// JSON body, use a type that matches the sender's payload or pass through
// with a handler that calls accept to validate the payload before
// resuming.
pub fn webhook_url[T](ctx context.Context, t Token[T], config UrlConfig) !string {
	return sign_url(ctx, t.name, '', config)
}

fn sign_url(ctx context.Context, token string, value string, config UrlConfig) !string {
	route := if config.through != '' { config.through } else { route_name }
	mut params := config.params.clone()
	params[token_param] = token
	if value != '' {
		params[value_param] = value
	}
	if config.expires > 0 {
		return urls.temporary_signed_route(ctx, route, config.expires, params)
	}
	if !is_zero(config.expires_at) {
		return urls.temporary_signed_route_until(ctx, route, config.expires_at, params)
	}
	return urls.signed_route(ctx, route, params)
}

// Accepted holds the decoded value and resume outcome that accept
// returns.
pub struct Accepted[T] {
pub:
	// value is the decoded resume value from the signed URL or webhook
	// body.
	value T
	// outcome reports whether the run that owns the token took the value
	// (.delivered), no unfinished run owns it, such as when someone clicks
	// a link after the run finished (.not_found), or the resume awaits a
	// transaction commit (.on_commit).
	outcome ResumeOutcome
}

// accept verifies a signed resume or webhook request on a route targeted
// by through, resumes the run that owns the token, and returns the
// decoded value:
//
//	fn decided(mut r web.Request) web.Response {
//		resumed := workflow.accept[workflows.Decision](mut r) or { return web.fail(err) }
//		if resumed.outcome == .not_found {
//			return web.view('expenses.already-decided', {})
//		}
//		return web.view('expenses.decided', {'approved': resumed.value == .approved})
//	}
//
// accept returns a web.HttpError without resuming any run when the
// signature is invalid or expired (403), when the request method is HEAD
// (405), or when the URL is not a resume URL or its JSON body cannot
// decode as T (400).
pub fn accept[T](mut r web.Request) !Accepted[T] {
	raw := accepted_value(mut r)!
	value := json2.decode[T](raw.value) or {
		if raw.fixed {
			return error("workflow: the value of the resume URL doesn't decode as ${typeof[T]().name}: ${decode_message(err)}")
		}
		return web.HttpError{
			status:  400
			message: "The body doesn't decode as ${typeof[T]().name}."
			cause:   err
		}
	}
	mut w := from_function(r, 'workflow.accept')
	outcome := w.resume(r, raw.token, raw.value)!
	return Accepted[T]{
		value:   value
		outcome: outcome
	}
}

// AcceptedValue is the token of a resume request and its value, as JSON,
// and whether the URL holds the value.
struct AcceptedValue {
	token string
	value string
	fixed bool
}

// accepted_value verifies a resume request and returns its token and its
// value.
fn accepted_value(mut r web.Request) !AcceptedValue {
	if r.method == 'HEAD' {
		return web.HttpError{
			status:  405
			message: "A HEAD request doesn't resume a workflow."
		}
	}
	urls.verify(r, r.raw_path, r.raw_query) or {
		if err is urls.ExpiredSignature {
			return web.HttpError{
				status:  403
				message: 'This link has expired.'
				cause:   err
			}
		}
		if err is urls.InvalidSignature {
			return web.HttpError{
				status:  403
				message: 'Invalid signature.'
				cause:   err
			}
		}
		return err
	}
	// The signature covers the query as it arrived, so read it raw, before
	// any middleware changed the input.
	values := urllib.parse_query(r.raw_query) or { urllib.new_values() }
	query := values.to_map()
	token := (query[token_param] or { [''] })[0]
	if token == '' {
		return web.HttpError{
			status:  400
			message: "The URL isn't a workflow resume URL."
		}
	}
	if fixed := query[value_param] {
		if fixed.len > 0 {
			return AcceptedValue{
				token: token
				value: fixed[0]
				fixed: true
			}
		}
	}
	body := r.body
	if body.trim_space() == '' {
		return AcceptedValue{
			token: token
			value: 'null'
		}
	}
	parsed := jinja.from_json(body) or {
		return web.HttpError{
			status:  400
			message: 'Invalid JSON body: ${err.msg()}'
			cause:   err
		}
	}
	return AcceptedValue{
		token: token
		value: jinja.marshal(parsed) or { body }
	}
}

// routes registers the built-in GET and POST /_workflow/resume endpoint
// under route_name. The laravel module mounts it outside the web
// middleware when the application has workflows, so external webhooks can
// POST without CSRF tokens.
pub fn routes(mut route routing.Router) {
	route.get(resume_path, accept_handler).name(route_name)
	route.post(resume_path, accept_handler)
}

fn accept_handler(mut r web.Request) web.Response {
	raw := accepted_value(mut r) or { return web.fail(err) }
	mut w := from_function(r, 'workflow.accept')
	outcome := w.resume(r, raw.token, raw.value) or { return web.fail(err) }
	if outcome == .not_found {
		return web.no_content().with_status(404)
	}
	return web.no_content().with_status(202)
}
