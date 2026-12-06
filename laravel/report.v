module laravel

import context
import laravel.web

// report reports err without stopping what is running, from code that has
// a context rather than a request, such as a job, a command or a shared
// service:
//
//	search.index(ctx, post) or {
//		laravel.report(ctx, error('indexing post ${post.id}: ${err.msg()}'))
//	}
//
// It logs err and passes it to the report hook of Options.errors, unless
// err isn't a server error that the application is at fault for (such as
// a 404) or a hook ignores it. During a request it reports as
// web.report(r, err) does.
pub fn report(ctx context.Context, err IError) {
	web.report(ctx, err)
}
