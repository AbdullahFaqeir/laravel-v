module gosuite

import context
import laravel.db
import laravel.schema

fn json_cases() []Case {
	return [
		Case{'JSON paths read, compare and write documents', json_paths},
		Case{'JSON null reads as NULL on every database', json_null},
		Case{'grouping and ordering by the same JSON path', json_groups},
	]
}

// create builds a table again, as the Go tests' helper of the same name
// does.
fn create(ctx context.Context, table string, define fn (mut table schema.Blueprint)) ! {
	schema.drop_if_exists(ctx, table)!
	schema.create(ctx, table, define)!
}

fn names(ctx context.Context, q db.Query) ![]string {
	return q.order_by('id').pluck[string](ctx, 'name')
}

fn same_names(ctx context.Context, q db.Query, want []string, what string) ! {
	got := names(ctx, q) or { return error('${what}: ${err.msg()}') }
	if got != want {
		return error('${what}: names are ${got}, want ${want}')
	}
}

struct LangRow {
	language string
}

fn json_paths(ctx context.Context) ! {
	dialect := db.dialect_of(ctx)!
	create(ctx, 'dbtest_settings', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.json('options')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_settings') or {}
	}
	settings := db.table('dbtest_settings')
	settings.insert_many(ctx, [
		{
			'name':    'taylor'
			'options': '{"language": "en", "languages": ["en", "de"], "size": 3, "notifications": {"mentions": true}, "theme": "dark"}'
		},
		{
			'name':    'abigail'
			'options': '{"language": "fr", "languages": ["fr"], "size": 12, "notifications": {"mentions": false}}'
		},
	])!

	nobody := []string{}
	same_names(ctx, settings.where('options->language', '=', 'en'), ['taylor'], 'a key')!
	same_names(ctx, settings.where('options->languages[0]', '=', 'fr'), ['abigail'], 'an element')!
	same_names(ctx, settings.where('options->notifications->mentions', '=', true), ['taylor'],
		'a nested boolean')!
	same_names(ctx, settings.where('options->size', '>', 5), ['abigail'], 'a number')!
	same_names(ctx, settings.where('options->size', '=', 3), ['taylor'], 'a number equal')!
	same_names(ctx, settings.where_null('options->theme'), ['abigail'], 'a missing key')!
	same_names(ctx, settings.where_in('options->language', ['fr', 'de']), ['abigail'],
		'a list')!
	same_names(ctx, settings.where_between('options->size', 10, 20), ['abigail'], 'a range')!
	same_names(ctx, settings.where_json_contains('options->languages', 'de'), ['taylor'],
		'contains')!
	same_names(ctx, settings.where_json_contains('options->languages', db.json(['de', 'en'])),
		['taylor'], 'contains each')!
	same_names(ctx, settings.where_json_contains('options->languages', db.json(['de', 'fr'])),
		nobody, 'contains some')!
	same_names(ctx, settings.where_json_contains('options->languages', db.json([]string{})),
		['taylor', 'abigail'], 'an array contains no values')!
	same_names(ctx, settings.where_json_contains('options->missing', db.json([]string{})),
		nobody, 'a missing path contains no values')!
	same_names(ctx, settings.where_json_doesnt_contain('options->languages', 'de'), [
		'abigail',
	], "doesn't contain")!
	same_names(ctx, settings.where_json_doesnt_contain('options->missing', 'de'), ['taylor', 'abigail'],
		"a missing path doesn't contain")!
	same_names(ctx, settings.where_json_length('options->languages', '>', 1), ['taylor'],
		'length')!
	same_names(ctx, settings.where_json_contains_key('options->theme'), ['taylor'], 'has a key')!
	same_names(ctx, settings.where_json_contains_key('options->notifications->mentions'),
		['taylor', 'abigail'], 'has a nested key')!
	same_names(ctx, settings.where_json_contains_key('options->languages[1]'), ['taylor'],
		'has an element')!
	same_names(ctx, settings.where_json_contains_key('options->missing->theme'), nobody,
		'a key of a missing object')!
	same_names(ctx, settings.where_json_contains_key('options->language->theme'), nobody,
		'a key of a string')!
	same_names(ctx, settings.where_json_doesnt_contain_key('options->theme'), ['abigail'],
		"doesn't have a key")!
	same_names(ctx, settings.where_json_doesnt_contain_key('options->languages[1]'), [
		'abigail',
	], "doesn't have an element")!
	// MySQL's JSON functions return text in a binary collation.
	same_names(ctx, settings.where_like('options->theme', 'DARK', false), ['taylor'], 'like on a key ignores case')!
	same_names(ctx, settings.where_not_like('options->language', 'EN', false), ['abigail'],
		'not like on a key ignores case')!
	// names orders by id last, so this order is read on its own.
	by_key := settings.order_by_desc('options->language').pluck[string](ctx, 'name')!
	check(by_key == ['abigail', 'taylor'], 'ordered by a key: names are ${by_key}')!

	// SQLite has no containment, so it can't tell that one object holds
	// another's keys.
	contains := settings.where_json_contains('options->notifications', db.json({
		'mentions': true
	}))
	if dialect == .sqlite {
		message := failure(fn [ctx, contains] () ! {
			contains.count(ctx)!
		})
		check(message.contains('SQLite'), "an object's containment on SQLite gave `${message}`, want an error that names SQLite")!
	} else {
		mentioned := contains.count(ctx)!
		check(mentioned == 1, "an object's containment counted ${mentioned}, want 1")!
	}

	// MariaDB keeps JSON as text, so it sorts 12 before 3.
	if dialect != .mariadb {
		by_size := settings.order_by_desc('options->size').pluck[string](ctx, 'name')!
		check(by_size == ['abigail', 'taylor'], 'ordered by a number: names are ${by_size}')!
	}

	languages := settings.order_by('id').pluck[string](ctx, 'options->language')!
	check(languages == ['en', 'fr'], 'languages are ${languages}')!
	selected := settings.select('options->language as language').order_by('id').get[LangRow](ctx)!
	check(selected.len == 2 && selected[1].language == 'fr', 'selected ${selected}, want an alias holding fr')!

	n := settings.where('name', '=', 'taylor').update(ctx, {
		'options->language':                'es'
		'options->size':                    4
		'options->notifications->mentions': false
		'name':                             'otwell'
	})!
	check(n == 1, 'Update matched ${n}, want 1')!
	same_names(ctx, settings.where('options->language', '=', 'es').where('options->size',
		'=', 4).where('options->notifications->mentions', '=', false).where_json_contains('options->languages',
		'de'), ['otwell'], 'after Update')!

	message := failure(fn [ctx, settings] () ! {
		settings.where('options->bad key', '=', 1).count(ctx)!
	})
	check(message.contains('bad key'), 'a key with a space counted with `${message}`, want an error that names it')!
}

// json_null is public so that the MySQL test can also run it on a
// connection with a binary collation, as the Go test does.
pub fn json_null(ctx context.Context) ! {
	create(ctx, 'dbtest_json_nulls', fn (mut table schema.Blueprint) {
		table.id()
		table.string('name')
		table.json('options')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_json_nulls') or {}
	}
	settings := db.table('dbtest_json_nulls')
	settings.insert_many(ctx, [
		{
			'name':    'null'
			'options': '{"theme": null}'
		},
		{
			'name':    'text'
			'options': '{"theme": "null"}'
		},
		{
			'name':    'missing'
			'options': '{}'
		},
	])!
	same_names(ctx, settings.where_null('options->theme'), ['null', 'missing'], 'WhereNull')!
	same_names(ctx, settings.where_not_null('options->theme'), ['text'], 'WhereNotNull')!
	same_names(ctx, settings.where('options->theme', '=', db.null), ['null', 'missing'],
		'Where = nil')!

	themes := settings.order_by('id').pluck[db.Value](ctx, 'options->theme')!
	check(themes.len == 3 && themes[0].is_null() && themes[1].string_or('') == 'null'
		&& themes[2].is_null(), 'themes are ${themes}, want NULL, null, and NULL')!
}

struct LangGroup {
	language string
	total    i64
}

fn json_groups(ctx context.Context) ! {
	create(ctx, 'dbtest_json_groups', fn (mut table schema.Blueprint) {
		table.id()
		table.json('options')
	})!
	defer {
		schema.drop_if_exists(ctx, 'dbtest_json_groups') or {}
	}
	settings := db.table('dbtest_json_groups')
	settings.insert_many(ctx, [
		{
			'options': '{"language": "fr", "size": 12}'
		},
		{
			'options': '{"language": "en", "size": 3}'
		},
		{
			'options': '{"language": "fr", "size": 12}'
		},
	])!
	languages := settings.select('options->language as language').select_raw('count(*) as total').group_by('options->language').order_by('options->language').get[LangGroup](ctx)!
	check(languages.len == 2 && languages[0].language == 'en' && languages[0].total == 1
		&& languages[1].language == 'fr' && languages[1].total == 2, 'groups are ${languages}')!

	// Without a group, a number still sorts as a number, except on
	// MariaDB, which sorts the JSON's text.
	sizes := settings.select('id').order_by_desc('options->size').order_by('id').pluck[i64](ctx,
		'id')!
	if db.dialect_of(ctx)! != .mariadb {
		check(sizes == [i64(1), 3, 2], 'ids by size are ${sizes}, want [1, 3, 2]')!
	}
}
