module schema

import context
import laravel.db

// alter_sqlite runs a table's changes on SQLite, which can add a plain
// column, rename a column and work with indexes, and nothing else: for
// the other changes, Laravel makes the table again with the change, copies
// its rows, and puts it in the old one's place. That runs with foreign
// key checks off, which a transaction under way can't turn off.
fn alter_sqlite(ctx context.Context, b &Blueprint) ! {
	if !db.in_transaction(ctx) {
		return db.sqlite_without_foreign_keys(ctx, true, fn [b] (tx context.Context) ! {
			alter_sqlite(tx, b)!
		})
	}
	mut rebuilding := []&Command{}
	for command in b.commands {
		if needs_rebuild(command) {
			rebuilding << command
			continue
		}
		if rebuilding.len > 0 {
			rebuild(ctx, b, rebuilding)!
			rebuilding = []&Command{}
		}
		run(ctx, sqlite_in_place(ctx, b, command)!)!
	}
	if rebuilding.len > 0 {
		rebuild(ctx, b, rebuilding)!
	}
}

fn needs_rebuild(command &Command) bool {
	match command.kind {
		.change_column, .drop_column, .add_foreign, .drop_foreign, .drop_primary, .add_check,
		.drop_check {
			return true
		}
		.add_index {
			return command.index.kind == .primary
		}
		.add_column {
			c := command.column
			expression := c.has_default && c.default_value is db.Raw
			required := !c.can_be_null && !c.has_default && !c.current && !c.generated()
			return c.increments || c.stored != '' || c.current || expression || required
		}
		else {
			return false
		}
	}
}

struct IndexShape {
	unique bool
}

fn sqlite_in_place(ctx context.Context, b &Blueprint, command &Command) ![]string {
	if command.kind != .rename_index {
		return b.alter_sql(command)
	}
	// SQLite can't rename an index, so it's dropped and made again.
	unique := db.select_one[bool](ctx, 'select "unique" from pragma_index_list(?) where name = ?',
		b.table, command.name) or {
		if db.is_not_found(err) {
			return error('schema: `${b.table}` has no index named `${command.name}`')
		}
		return err
	}
	keys := db.select[string](ctx, 'select name from pragma_index_info(?) order by seqno',
		command.name)!
	index := &Index{
		kind:     if unique { IndexKind.unique } else { IndexKind.plain }
		its_name: command.to
		columns:  keys
	}
	mut statements := ['drop index ${b.quote(command.name)}']
	statements << b.index_sql(index)!
	return statements
}

fn rebuild(ctx context.Context, b &Blueprint, commands []&Command) ! {
	check_rebuildable(ctx, b.table)!
	mut table := load_sqlite_table(ctx, b.table)!
	for command in commands {
		table.apply(b, command)!
	}
	run(ctx, table.rebuild_sql(b))!
}

// check_rebuildable refuses a rebuild that SQLite would turn into deleted
// or changed rows: with foreign key checks on, dropping the table runs
// the actions of the keys that refer to it.
fn check_rebuildable(ctx context.Context, table string) ! {
	enforced := db.select_one[i64](ctx, 'pragma foreign_keys')!
	if enforced == 0 {
		return
	}
	referencing := db.select[string](ctx, "select distinct m.name from sqlite_master m join pragma_foreign_key_list(m.name) f where m.type = 'table' and f.\"table\" = ? collate nocase order by m.name = ? collate nocase",
		table, table)!
	if referencing.len == 0 {
		return
	}
	return error("schema: SQLite rebuilds `${table}` to make this change, which it can't do in a transaction with foreign key checks on while `${referencing[0]}` refers to it: change the table in a migration, which turns the checks off")
}

// SqliteTable is a table's definition, read from the statement that
// created it.
struct SqliteTable {
mut:
	name string
	// items are the columns and constraints between the parentheses.
	items []SqliteItem
	// suffix is what follows them, such as `strict`.
	suffix   string
	indexes  []SqliteIndex
	triggers []string
}

struct SqliteItem {
mut:
	text string
	// column is the name of a column's item, and empty for a constraint.
	column string
	// source is the column of the old table that fills this one, and
	// empty for a new or a generated column.
	source     string
	constraint SqliteConstraint
}

struct SqliteConstraint {
mut:
	kind    string
	name    string
	columns []string
}

struct SqliteIndex {
	text    string
	columns []string
}

struct SqliteIndexRow {
	name string
	text string
}

fn load_sqlite_table(ctx context.Context, name string) !SqliteTable {
	definition := db.select_one[string](ctx, "select sql from sqlite_master where type = 'table' and name = ?",
		name) or {
		if db.is_not_found(err) {
			return error("schema: the table `${name}` doesn't exist")
		}
		return err
	}
	mut table := SqliteTable{
		name: name
	}
	open, closing := outer_parens(definition)
	if open < 0 {
		return error("schema: the definition of `${name}` can't be read: ${definition}")
	}
	table.suffix = definition[closing + 1..]
	generated := db.select[string](ctx, 'select name from pragma_table_xinfo(?) where hidden in (2, 3)',
		name)!
	for part in split_top_level(definition[open + 1..closing]) {
		mut item := SqliteItem{
			text: part
		}
		if constraint := parse_constraint(part) {
			item.constraint = constraint
		} else {
			item.column, _ = leading_identifier(part)
			if !contains_fold(generated, item.column) {
				item.source = item.column
			}
		}
		table.items << item
	}
	found := db.select[SqliteIndexRow](ctx, "select name, sql as text from sqlite_master where type = 'index' and tbl_name = ? and sql is not null",
		name)!
	for index in found {
		keys := db.select[string](ctx, "select coalesce(name, '') from pragma_index_info(?)",
			index.name)!
		table.indexes << SqliteIndex{
			text:    index.text
			columns: keys
		}
	}
	table.triggers = db.select[string](ctx, "select sql from sqlite_master where type = 'trigger' and tbl_name = ? and sql is not null",
		name)!
	return table
}

fn (mut t SqliteTable) apply(b &Blueprint, command &Command) ! {
	match command.kind {
		.add_column, .change_column {
			definition := b.column_sql(command.column)!
			mut item := SqliteItem{
				text:   definition
				column: command.column.name
			}
			if command.kind == .add_column {
				// A new column goes after the others, before the
				// table's constraints.
				mut at := t.items.len
				for i, existing in t.items {
					if existing.column == '' {
						at = i
						break
					}
				}
				t.items.insert(at, item)
				return
			}
			at := t.column(command.column.name)
			if at < 0 {
				return error('schema: `${t.name}` has no column `${command.column.name}` to change')
			}
			if !command.column.generated() {
				item.source = t.items[at].source
			}
			t.items[at] = item
		}
		.drop_column {
			for column in command.columns {
				at := t.column(column)
				if at < 0 {
					return error('schema: `${t.name}` has no column `${column}` to drop')
				}
				t.items.delete(at)
				t.items = t.items.filter(!contains_fold(it.constraint.columns, column))
				t.indexes = t.indexes.filter(!contains_fold(it.columns, column))
			}
		}
		.add_index {
			t.drop_primary()!
			t.items << SqliteItem{
				text: 'primary key (${b.quote_all(command.index.columns)})'
			}
		}
		.drop_primary {
			t.drop_primary()!
		}
		.add_foreign {
			t.items << SqliteItem{
				text: b.foreign_key_sql(command.foreign)
			}
		}
		.add_check {
			t.items << SqliteItem{
				text: b.check_sql(command)
			}
		}
		.drop_foreign, .drop_check {
			kind := if command.kind == .drop_foreign { 'foreign key' } else { 'check' }
			mut at := -1
			for i, item in t.items {
				if item.constraint.kind == kind
					&& item.constraint.name.to_lower() == command.name.to_lower() {
					at = i
					break
				}
			}
			if at < 0 {
				return error('schema: `${t.name}` has no ${kind} named `${command.name}`')
			}
			t.items.delete(at)
		}
		else {}
	}
}

fn (t &SqliteTable) column(name string) int {
	for i, item in t.items {
		if item.column != '' && item.column.to_lower() == name.to_lower() {
			return i
		}
	}
	return -1
}

fn (mut t SqliteTable) drop_primary() ! {
	for item in t.items {
		if item.column != '' && contains_word(item.text, 'primary key') {
			return error('schema: the column `${item.column}` of `${t.name}` is its primary key: change the column to give the table another one')
		}
	}
	t.items = t.items.filter(it.constraint.kind != 'primary key')
}

fn (t &SqliteTable) rebuild_sql(b &Blueprint) []string {
	temporary := b.quote('__temp__' + t.name)
	table := b.quote(t.name)
	mut definitions := []string{}
	mut targets := []string{}
	mut sources := []string{}
	for item in t.items {
		definitions << item.text
		if item.column != '' && item.source != '' {
			targets << b.quote(item.column)
			sources << b.quote(item.source)
		}
	}
	mut statements := ['create table ${temporary} (${definitions.join(', ')})${t.suffix}']
	if targets.len > 0 {
		statements << 'insert into ${temporary} (${targets.join(', ')}) select ${sources.join(', ')} from ${table}'
	}
	statements << 'drop table ${table}'
	// Without this, renaming the table would rewrite the tables and
	// views that refer to it, to refer to the temporary one's name.
	statements << 'pragma legacy_alter_table = on'
	statements << 'alter table ${temporary} rename to ${table}'
	statements << 'pragma legacy_alter_table = off'
	for index in t.indexes {
		statements << index.text
	}
	statements << t.triggers
	return statements
}

// unquoted returns the positions of a statement's bytes that are outside
// quotes: a string, or a name in ", ` or [].
fn unquoted(text string) []int {
	mut positions := []int{cap: text.len}
	mut closing := u8(0)
	for i := 0; i < text.len; i++ {
		c := text[i]
		if closing != 0 {
			if c == closing {
				closing = 0
			}
		} else if c == `'` || c == `"` || c == `\`` {
			closing = c
		} else if c == `[` {
			closing = `]`
		} else {
			positions << i
		}
	}
	return positions
}

// outer_parens finds the parentheses around a table's columns.
fn outer_parens(text string) (int, int) {
	mut open := -1
	mut closing := 0
	mut depth := 0
	for i in unquoted(text) {
		c := text[i]
		if c == `(` {
			if depth == 0 && open < 0 {
				open = i
			}
			depth++
		} else if c == `)` {
			depth--
			if depth == 0 && open >= 0 && closing == 0 {
				closing = i
			}
		}
	}
	if closing == 0 {
		return -1, -1
	}
	return open, closing
}

// split_top_level splits a list at the commas outside parentheses.
fn split_top_level(body string) []string {
	mut parts := []string{}
	mut depth := 0
	mut start := 0
	for i in unquoted(body) {
		c := body[i]
		if c == `(` {
			depth++
		} else if c == `)` {
			depth--
		} else if c == `,` && depth == 0 {
			parts << body[start..i].trim_space()
			start = i + 1
		}
	}
	parts << body[start..].trim_space()
	return parts
}

// leading_identifier reads the name that starts a piece of SQL, quoted or
// not, and returns it with what follows.
fn leading_identifier(piece string) (string, string) {
	text := piece.trim_space()
	if text == '' {
		return '', ''
	}
	closing := match text[0] {
		`"` { u8(`"`) }
		`\`` { u8(`\``) }
		`[` { u8(`]`) }
		else { u8(0) }
	}
	if closing == 0 {
		end := text.index_any(' \t\n(')
		if end < 0 {
			return text, ''
		}
		return text[..end], text[end..]
	}
	mut name := []u8{}
	mut i := 1
	for i < text.len {
		if text[i] != closing {
			name << text[i]
			i++
			continue
		}
		if i + 1 < text.len && text[i + 1] == closing && closing != `]` {
			name << closing
			i += 2
			continue
		}
		return name.bytestr(), text[i + 1..]
	}
	return name.bytestr(), ''
}

// parse_constraint reads a table constraint, and returns none for a
// column's definition.
fn parse_constraint(piece string) ?SqliteConstraint {
	mut constraint := SqliteConstraint{}
	mut rest := piece.trim_space()
	if has_keyword(rest, 'constraint') {
		name, after := leading_identifier(rest['constraint'.len..])
		constraint.name = name
		rest = after.trim_space()
	}
	for kind in ['primary key', 'foreign key', 'unique', 'check'] {
		if !has_keyword(rest, kind) {
			continue
		}
		constraint.kind = kind
		if kind != 'check' {
			open, closing := outer_parens(rest)
			if open >= 0 {
				for column in split_top_level(rest[open + 1..closing]) {
					name, _ := leading_identifier(column)
					constraint.columns << name
				}
			}
		}
		return constraint
	}
	if constraint.name != '' {
		return constraint
	}
	return none
}

fn has_keyword(text string, keyword string) bool {
	if text.len < keyword.len || text[..keyword.len].to_lower() != keyword {
		return false
	}
	return text.len == keyword.len || text[keyword.len] in [u8(` `), `\t`, `\n`, `(`]
}

// contains_word reports whether SQL holds words outside its quotes.
fn contains_word(text string, words string) bool {
	mut plain := []u8{}
	for i in unquoted(text) {
		plain << text[i]
	}
	return plain.bytestr().to_lower().contains(words)
}

fn contains_fold(names []string, name string) bool {
	return names.any(it.to_lower() == name.to_lower())
}
