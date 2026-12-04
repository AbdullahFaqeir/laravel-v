module meta

fn test_attributes_read_whatever_path_they_were_written_with() {
	// As a struct inside the framework's folder writes them.
	assert has(['db.Skip'], 'Skip')
	assert value(['db.Column', "db.Column_name: 'name'"], 'Column', 'name') or { '' } == 'name'
	// As an application writes them.
	assert has(['laravel.db', 'Skip'], 'Skip')
	assert value(['laravel.db', 'Column', "Column_name: 'title'"], 'Column', 'name') or { '' } == 'title'
	assert has(['laravel.db', 'Column', "Column_name: 'refund'", 'laravel.db', 'Embed'], 'Embed')
	assert !has(['laravel.db', 'Column', "Column_name: 'refund'"], 'Embed')
	assert !has(['Skipped'], 'Skip')
	assert value(['db.Skip'], 'Column', 'name') == none
}
