module bootstrap

import laravel.view
import laravel.web

// HandleAppearance shares the appearance the user picked (light, dark or
// system), from the appearance cookie the settings page sets, with the
// root view, which marks the page dark before it draws.
struct HandleAppearance {}

fn (m HandleAppearance) handle(mut r web.Request, next web.Next) web.Response {
	appearance := r.cookie_value('appearance')
	view.share(mut r, 'appearance', if appearance in ['light', 'dark', 'system'] {
		appearance
	} else {
		'system'
	})
	return next(mut r)
}
