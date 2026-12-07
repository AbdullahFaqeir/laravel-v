module laraveltest

import context
import sync
import time
import laravel.db
import laravel.log
import laravel.queuetest
import laravel.tracing
import laravel.urls

// Reports records the errors an application reports, in a request or
// outside one, such as in a job or a command.
@[heap]
struct Reports {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	errs []IError
}

fn (mut r Reports) add(err IError) {
	r.mu.lock()
	r.errs << err
	r.mu.unlock()
}

fn (mut r Reports) all() []IError {
	r.mu.lock()
	defer {
		r.mu.unlock()
	}
	return r.errs.clone()
}

fn (c &Client) reported_all() []IError {
	if isnil(c.reported) {
		return []IError{}
	}
	mut r := c.reported
	return r.all()
}

// assert_reported fails unless the application reported target, or an
// error that wraps it, during the test: in a request, a command, a job or
// with laravel.report:
//
//	client.attempt(jobs.IndexPost{post_id: post.id}).assert_succeeded()
//	client.assert_reported(search.unavailable)
pub fn (c &Client) assert_reported(target IError) &Client {
	reported := c.reported_all()
	if !reported.any(matches_error(it, target)) {
		c.fail('the application reported ${describe_errors(reported)}, want ${describe_error(target)} among them')
	}
	return c
}

// assert_nothing_reported fails if the application reported any error
// during the test.
pub fn (c &Client) assert_nothing_reported() &Client {
	reported := c.reported_all()
	if reported.len > 0 {
		c.fail('the application reported ${describe_errors(reported)}, want none')
	}
	return c
}

fn (c &Client) fail(msg string) {
	if !isnil(c.failures) {
		mut failures := c.failures
		failures.add(msg)
		return
	}
	panic(msg)
}

// route is the URL of the named route with params, failing the test when
// there's no such route:
//
//	client.get(client.route('posts.show', {'post': post.id.str()})).assert_ok()
pub fn (c &Client) route(name string, params urls.Params) string {
	return urls.route(c.context(), name, params) or {
		panic('laraveltest: building the route "${name}" failed: ${err.msg()}')
	}
}

// signed_route is a signed URL of the named route with params.
pub fn (c &Client) signed_route(name string, params urls.Params) string {
	return urls.signed_route(c.context(), name, params) or {
		panic('laraveltest: building the signed route "${name}" failed: ${err.msg()}')
	}
}

// temporary_signed_route is a signed URL of the named route with params
// that expires after lifetime.
pub fn (c &Client) temporary_signed_route(name string, lifetime time.Duration, params urls.Params) string {
	return urls.temporary_signed_route(c.context(), name, lifetime, params) or {
		panic('laraveltest: building the temporary signed route "${name}" failed: ${err.msg()}')
	}
}

// tick runs the application's tick named name once, with the client's
// context, so its queries share the test's transaction, and returns its
// error. Its lines carry the tick's name and it's a span, as the server
// runs it; a tick the application doesn't have fails the test.
pub fn (c &Client) tick(name string) ! {
	for tick in c.app.ticks() {
		if tick.name == name {
			mut ctx := log.with_entry(c.context(), log.attr('tick', name))
			mut span := ?tracing.Span(none)
			if mut tracer := tracing.tracer_of(ctx) {
				sctx, s := tracer.start(ctx, tick.name, .internal, time.now(), [])
				ctx = sctx
				span = s
			}
			tick.run(ctx) or {
				if mut s := span {
					s.end(err)
				}
				return err
			}
			if mut s := span {
				s.end(none)
			}
			return
		}
	}
	panic('laraveltest: the application has no tick named "${name}"')
}

// attempt runs one attempt of job, through its middleware as a worker
// runs it, with the client's context, so it shares the test's
// transaction, and returns its result:
//
//	client.attempt(jobs.ProcessPodcast{podcast_id: podcast.id}).assert_released_after(30 * time.second)
pub fn (c &Client) attempt[T](job T) queuetest.Result {
	return queuetest.attempt(c.context(), job, 1)
}

// on_connection returns a copy of c whose database assertions and
// context use the named connection instead of the default one:
//
//	client.on_connection('reporting').assert_database_count('audits', 1)
//
// Its requests' handlers choose their connections themselves.
pub fn (c &Client) on_connection(name string) &Client {
	return c.with_context(fn [name] (ctx context.Context) context.Context {
		return db.connection(ctx, name)
	})
}
