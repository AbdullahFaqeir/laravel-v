// Module resources embeds the application's views in the binary, so it
// runs without its resources/views directory. In debug mode the views are
// read from disk when it's there, so an edited view shows without a
// rebuild. List each view here when you add one.
module resources

// views holds the application's views, by their paths inside
// resources/views.
pub const views = {
	'app.html': $embed_file('views/app.html').to_string()
}
