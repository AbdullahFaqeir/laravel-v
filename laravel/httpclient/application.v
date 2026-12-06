module httpclient

import context
import time

const client_key = 'laravel.httpclient'

// with_client returns ctx carrying an application's client, which the
// module's functions send through.
pub fn with_client(ctx context.Context, client Client) context.Context {
	boxed := &Client{
		...client
	}
	return context.with_value(ctx, client_key, context.Any(boxed))
}

// client_of returns the client ctx carries, if any.
pub fn client_of(ctx context.Context) ?&Client {
	if value := ctx.value(client_key) {
		if value is &Client {
			return value
		}
	}
	return none
}

// application returns a client that sends through the client of the
// application each request's ctx carries.
fn application() Client {
	return Client{
		app: true
	}
}

// get sends a GET request through the client of the application ctx carries, as Client.get does:
//
//	res := httpclient.get(r, 'https://api.github.com/users/taylorotwell')!
//
// It panics when ctx carries no application.
pub fn get(ctx context.Context, url string) !&Response {
	return application().get(ctx, url)
}

// head sends a HEAD request through the application's client, as
// Client.head does.
pub fn head(ctx context.Context, url string) !&Response {
	return application().head(ctx, url)
}

// post sends a POST request through the application's client, as
// Client.post does. Give it a body first with json, form, body or
// body_file.
pub fn post(ctx context.Context, url string) !&Response {
	return application().post(ctx, url)
}

// put sends a PUT request through the application's client.
pub fn put(ctx context.Context, url string) !&Response {
	return application().put(ctx, url)
}

// patch sends a PATCH request through the application's client.
pub fn patch(ctx context.Context, url string) !&Response {
	return application().patch(ctx, url)
}

// delete sends a DELETE request through the application's client.
pub fn delete(ctx context.Context, url string) !&Response {
	return application().delete(ctx, url)
}

// get_json sends a GET request through the application's client and
// reads the body as T, as Client.get_json does.
pub fn get_json[T](ctx context.Context, url string) !T {
	return send_json[T](application(), ctx, 'GET', url, 'httpclient.get_json')
}

// post_json sends a POST request through the application's client and
// reads the body as T, as Client.post_json does.
pub fn post_json[T](ctx context.Context, url string) !T {
	return send_json[T](application(), ctx, 'POST', url, 'httpclient.post_json')
}

// put_json sends a PUT request through the application's client and
// reads the body as T, as Client.put_json does.
pub fn put_json[T](ctx context.Context, url string) !T {
	return send_json[T](application(), ctx, 'PUT', url, 'httpclient.put_json')
}

// patch_json sends a PATCH request through the application's client and
// reads the body as T, as Client.patch_json does.
pub fn patch_json[T](ctx context.Context, url string) !T {
	return send_json[T](application(), ctx, 'PATCH', url, 'httpclient.patch_json')
}

// delete_json sends a DELETE request through the application's client and
// reads the body as T, as Client.delete_json does.
pub fn delete_json[T](ctx context.Context, url string) !T {
	return send_json[T](application(), ctx, 'DELETE', url, 'httpclient.delete_json')
}

// send sends a request through the application's client, as Client.send
// does.
pub fn send(ctx context.Context, method string, url string) !&Response {
	return application().send(ctx, method, url)
}

// stream sends a request through the application's client and returns as
// its response's headers arrive, as Client.stream does.
pub fn stream(ctx context.Context, method string, url string) !&Stream {
	return application().stream(ctx, method, url)
}

// base_url returns a client of the application's, set as Client.base_url sets it.
pub fn base_url(base string) Client {
	return application().base_url(base)
}

// header returns a client of the application's, set as Client.header sets it.
pub fn header(name string, value string) Client {
	return application().header(name, value)
}

// headers returns a client of the application's, set as Client.headers sets it.
pub fn headers(headers map[string]string) Client {
	return application().headers(headers)
}

// accept returns a client of the application's, set as Client.accept sets it.
pub fn accept(content_type string) Client {
	return application().accept(content_type)
}

// accept_json returns a client of the application's, set as Client.accept_json sets it.
pub fn accept_json() Client {
	return application().accept_json()
}

// token returns a client of the application's, set as Client.token sets it.
pub fn token(token string) Client {
	return application().token(token)
}

// basic_auth returns a client of the application's, set as Client.basic_auth sets it.
pub fn basic_auth(username string, password string) Client {
	return application().basic_auth(username, password)
}

// user_agent returns a client of the application's, set as Client.user_agent sets it.
pub fn user_agent(user_agent string) Client {
	return application().user_agent(user_agent)
}

// query returns a client of the application's, set as Client.query sets it.
pub fn query(values Values) Client {
	return application().query(values)
}

// query_param returns a client of the application's, set as Client.query_param sets it.
pub fn query_param(key string, value string) Client {
	return application().query_param(key, value)
}

// url_parameters returns a client of the application's, set as Client.url_parameters sets it.
pub fn url_parameters(pairs ...string) Client {
	return application().url_parameters(...pairs)
}

// form returns a client of the application's, set as Client.form sets it.
pub fn form(values Values) Client {
	return application().form(values)
}

// body returns a client of the application's, set as Client.body sets it.
pub fn body(body []u8, content_type string) Client {
	return application().body(body, content_type)
}

// body_file returns a client of the application's, set as Client.body_file sets it.
pub fn body_file(path string, content_type string) Client {
	return application().body_file(path, content_type)
}

// attach returns a client of the application's, set as Client.attach sets it.
pub fn attach(field string, file Attachment) Client {
	return application().attach(field, file)
}

// timeout returns a client of the application's, set as Client.timeout sets it.
pub fn timeout(timeout time.Duration) Client {
	return application().timeout(timeout)
}

// total_timeout returns a client of the application's, set as Client.total_timeout sets it.
pub fn total_timeout(timeout time.Duration) Client {
	return application().total_timeout(timeout)
}

// connect_timeout returns a client of the application's, set as Client.connect_timeout sets it.
pub fn connect_timeout(timeout time.Duration) Client {
	return application().connect_timeout(timeout)
}

// transport returns a client of the application's, set as Client.transport sets it.
pub fn transport(transport RoundTripper) Client {
	return application().transport(transport)
}

// check_redirect returns a client of the application's, set as Client.check_redirect sets it.
pub fn check_redirect(policy RedirectPolicy) Client {
	return application().check_redirect(policy)
}

// retry returns a client of the application's, set as Client.retry sets it.
pub fn retry(times int, waits ...time.Duration) Client {
	return application().retry(times, ...waits)
}

// retry_when returns a client of the application's, set as Client.retry_when sets it.
pub fn retry_when(retry RetryWhen) Client {
	return application().retry_when(retry)
}

// ensure_successful returns a client of the application's, set as Client.ensure_successful sets it.
pub fn ensure_successful() Client {
	return application().ensure_successful()
}

// before_sending returns a client of the application's, set as Client.before_sending sets it.
pub fn before_sending(hook BeforeSending) Client {
	return application().before_sending(hook)
}

// after_response returns a client of the application's, set as Client.after_response sets it.
pub fn after_response(hook AfterResponse) Client {
	return application().after_response(hook)
}

// json returns a client of the application's that sends body as JSON, as
// Client.json does.
pub fn json[T](body T) Client {
	return application().json(body)
}
