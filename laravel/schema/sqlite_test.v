module schema

// The pieces that read a SQLite table's definition for a rebuild.

fn test_outer_parens_finds_the_column_list() {
	text := 'create table "a (b)" ("id" integer, "n" varchar check ("n" in (\'x)\', \'y\'))) strict'
	open, closing := outer_parens(text)
	assert text[open + 1..closing] == '"id" integer, "n" varchar check ("n" in (\'x)\', \'y\'))'
	assert text[closing + 1..] == ' strict'
	bad_open, bad_closing := outer_parens('create table t')
	assert bad_open == -1 && bad_closing == -1
}

fn test_split_top_level_keeps_nested_commas() {
	assert split_top_level('"id" integer, "price" decimal(8, 2), check ("a" in (\'x,y\', \'z\')), primary key ("a", "b")') == [
		'"id" integer',
		'"price" decimal(8, 2)',
		"check (\"a\" in ('x,y', 'z'))",
		'primary key ("a", "b")',
	]
}

fn test_leading_identifier_reads_quoted_and_plain_names() {
	mut name, mut rest := leading_identifier('"user id" integer not null')
	assert name == 'user id' && rest == ' integer not null'
	name, rest = leading_identifier('"say ""hi""" text')
	assert name == 'say "hi"' && rest == ' text'
	name, rest = leading_identifier('`tick` text')
	assert name == 'tick' && rest == ' text'
	name, rest = leading_identifier('[bracket name] text')
	assert name == 'bracket name' && rest == ' text'
	name, rest = leading_identifier('plain integer')
	assert name == 'plain' && rest == ' integer'
	name, rest = leading_identifier('alone')
	assert name == 'alone' && rest == ''
}

fn test_parse_constraint_tells_constraints_from_columns() {
	foreign := parse_constraint('constraint "posts_user_id_foreign" foreign key ("user_id") references "users" ("id") on delete cascade') or {
		panic('a foreign key was read as a column')
	}
	assert foreign.kind == 'foreign key' && foreign.name == 'posts_user_id_foreign'
		&& foreign.columns == ['user_id']
	primary := parse_constraint('primary key ("a", "b")') or { panic('a primary key was read as a column') }
	assert primary.kind == 'primary key' && primary.name == '' && primary.columns == ['a', 'b']
	checked := parse_constraint('CONSTRAINT price_check CHECK (price >= 0)') or {
		panic('a check was read as a column')
	}
	assert checked.kind == 'check' && checked.name == 'price_check' && checked.columns == []
	unique := parse_constraint('unique("email")') or { panic('a unique was read as a column') }
	assert unique.kind == 'unique' && unique.columns == ['email']
	if _ := parse_constraint('"primary" integer primary key autoincrement') {
		assert false, 'a column named primary was read as a constraint'
	}
	if _ := parse_constraint('"checked" integer') {
		assert false, 'a column whose name starts with a keyword was read as a constraint'
	}
}

fn test_contains_word_looks_outside_quotes() {
	assert contains_word('"id" integer PRIMARY KEY autoincrement', 'primary key')
	assert !contains_word('"primary key" integer', 'primary key')
	assert !contains_word("\"n\" text default 'primary key'", 'primary key')
}

fn test_index_names_follow_laravels_convention() {
	assert index_name('users', 'unique', ['email']) == 'users_email_unique'
	assert index_name('Blog.Posts', 'index', ['User-Id', 'title']) == 'blog_posts_user_id_title_index'
	assert table_name('user') == 'users'
	assert table_name('BlogPost') == 'blog_posts'
	assert table_name('analysis') == 'analyses'
	assert table_name('staff') == 'staff'
	assert table_name('salesperson') == 'salespeople'
}
