module mail

// views are Laravel's mail views, which the application's views reach as
// laravel::mail.message, laravel::mail.layout and laravel::mail.components,
// by their paths. An application replaces one with its own file in
// resources/views/vendor/laravel/mail.
pub const views = {
	'mail/components.html': $embed_file('views/components.html').to_string()
	'mail/layout.html':     $embed_file('views/layout.html').to_string()
	'mail/message.html':    $embed_file('views/message.html').to_string()
}
