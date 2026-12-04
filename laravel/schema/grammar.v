module schema

import laravel.db

fn (b &Blueprint) quote(identifier string) string {
	return db.quote(b.dialect, identifier)
}

fn (b &Blueprint) quote_all(identifiers []string) string {
	return identifiers.map(db.quote(b.dialect, it)).join(', ')
}

// literal writes text as a string in SQL.
fn (b &Blueprint) literal(text string) string {
	escaped := if b.mysql() { text.replace('\\', '\\\\') } else { text }
	return "'" + escaped.replace("'", "''") + "'"
}

// create_sql writes the statements that create the table.
fn (b &Blueprint) create_sql() ![]string {
	mut definitions := []string{}
	for command in b.commands {
		if command.kind == .add_column {
			definitions << b.column_sql(command.column)!
		}
	}
	primary := b.primary_key()
	if b.mysql() && primary != unsafe { nil } {
		definitions << 'primary key ${algorithm_of(primary)}(${b.quote_all(primary.columns)})'
	}
	for command in b.commands {
		if command.kind == .add_check {
			definitions << b.check_sql(command)
		}
	}
	if b.dialect == .sqlite {
		for command in b.commands {
			if command.kind == .add_foreign {
				definitions << b.foreign_key_sql(command.foreign)
			}
		}
		if primary != unsafe { nil } {
			definitions << 'primary key (${b.quote_all(primary.columns)})'
		}
	}
	verb := if b.is_temporary { 'create temporary table ' } else { 'create table ' }
	mut statement := verb + b.quote(b.table) + ' (' + definitions.join(', ') + ')'
	if b.mysql() {
		statement += b.mysql_table_options()
	}
	mut statements := [statement]
	for command in b.commands {
		if command.kind == .add_column {
			statements << b.column_extras(command.column)
		} else if command.kind == .add_index && command.index.kind == .primary
			&& b.dialect != .postgres {
			// The table's definition holds the primary key.
		} else if command.kind == .add_foreign && b.dialect == .sqlite {
			// SQLite can't add a foreign key afterwards, so the table's
			// definition holds it.
		} else if command.kind in [.table_comment, .add_check] {
		} else {
			statements << b.alter_sql(command)!
		}
	}
	if b.has_comment && b.dialect == .postgres {
		statements << 'comment on table ${b.quote(b.table)} is ${b.literal(b.table_comment)}'
	}
	return statements
}

fn (b &Blueprint) mysql_table_options() string {
	mut options := ''
	if b.table_charset != '' {
		options += ' default character set ' + b.table_charset
	}
	if b.table_collate != '' {
		options += ' collate ' + b.literal(b.table_collate)
	}
	if b.table_engine != '' {
		options += ' engine = ' + b.table_engine
	}
	if b.has_comment {
		options += ' comment = ' + b.literal(b.table_comment)
	}
	return options
}

fn (b &Blueprint) primary_key() &Index {
	for command in b.commands {
		if command.kind == .add_index && command.index.kind == .primary {
			return command.index
		}
	}
	return unsafe { nil }
}

// alter_sql writes the statements of one change to an existing table.
fn (b &Blueprint) alter_sql(command &Command) ![]string {
	table := b.quote(b.table)
	match command.kind {
		.add_column {
			definition := b.column_sql(command.column)!
			add := if b.mysql() { 'alter table ${table} add ' } else { 'alter table ${table} add column ' }
			mut statements := [
				add + definition + algorithm_sql(b.dialect, command.column.is_instant, command.column.its_lock),
			]
			statements << b.column_extras(command.column)
			return statements
		}
		.change_column {
			return b.change_sql(command.column)
		}
		.rename_column {
			return ['alter table ${table} rename column ${b.quote(command.name)} to ${b.quote(command.to)}']
		}
		.drop_column {
			verb := if b.mysql() { 'drop ' } else { 'drop column ' }
			parts := command.columns.map(verb + b.quote(it))
			return [
				'alter table ${table} ' + parts.join(', ') +
					algorithm_sql(b.dialect, command.instant, command.locking),
			]
		}
		.add_index {
			return b.index_sql(command.index)
		}
		.add_foreign {
			return [
				'alter table ${table} add ' + b.foreign_key_sql(command.foreign) +
					algorithm_sql(b.dialect, false, command.foreign.its_lock),
			]
		}
		.drop_primary {
			if b.mysql() {
				return ['alter table ${table} drop primary key']
			}
			return ['alter table ${table} drop constraint ${b.quote(b.table + '_pkey')}']
		}
		.drop_index {
			if b.mysql() {
				return ['alter table ${table} drop index ${b.quote(command.name)}']
			}
			if b.dialect == .postgres && command.index.kind == .unique {
				return ['alter table ${table} drop constraint ${b.quote(command.name)}']
			}
			return ['drop index ${b.quote(command.name)}']
		}
		.drop_foreign {
			if b.mysql() {
				return ['alter table ${table} drop foreign key ${b.quote(command.name)}']
			}
			return ['alter table ${table} drop constraint ${b.quote(command.name)}']
		}
		.rename_index {
			if b.mysql() {
				return ['alter table ${table} rename index ${b.quote(command.name)} to ${b.quote(command.to)}']
			}
			return ['alter index ${b.quote(command.name)} rename to ${b.quote(command.to)}']
		}
		.add_check {
			return ['alter table ${table} add ' + b.check_sql(command)]
		}
		.drop_check {
			if b.dialect == .mysql {
				return ['alter table ${table} drop check ${b.quote(command.name)}']
			}
			return ['alter table ${table} drop constraint ${b.quote(command.name)}']
		}
		.table_comment {
			if b.dialect == .postgres {
				return ['comment on table ${table} is ${b.literal(b.table_comment)}']
			}
			if b.mysql() {
				return ['alter table ${table} comment = ${b.literal(b.table_comment)}']
			}
			return []string{}
		}
	}
}

// column_extras writes what a new column needs beside its definition.
fn (b &Blueprint) column_extras(c &Column) []string {
	mut statements := []string{}
	if c.has_comment && b.dialect == .postgres {
		statements << 'comment on column ${b.quote(b.table)}.${b.quote(c.name)} is ${b.literal(c.its_comment)}'
	}
	if c.increments && c.starts_at != 0 {
		if b.dialect == .postgres {
			statements << 'select setval(pg_get_serial_sequence(${b.literal(b.quote(b.table))}, ${b.literal(c.name)}), ${c.starts_at}, false)'
		} else if b.mysql() {
			statements << 'alter table ${b.quote(b.table)} auto_increment = ${c.starts_at}'
		}
	}
	return statements
}

fn (b &Blueprint) change_sql(c &Column) ![]string {
	table := b.quote(b.table)
	if b.mysql() {
		definition := b.column_sql(c)!
		return ['alter table ${table} modify ' + definition +
			algorithm_sql(b.dialect, c.is_instant, c.its_lock)]
	}
	if c.generated() {
		return error("schema: PostgreSQL can't change `${c.name}` to a generated column: drop the column and add it again")
	}
	mut column_type := b.column_type(c)
	check := b.quote(b.table + '_' + c.name + '_check')
	if c.kind == .enumeration {
		column_type = 'varchar(255)'
	}
	column := 'alter column ${b.quote(c.name)} '
	mut kind := 'type ' + column_type + b.collate(c)
	if c.convert_using != '' {
		kind += ' using ' + c.convert_using
	}
	mut changes := [column + kind, 'drop constraint if exists ' + check]
	if c.kind == .enumeration {
		changes << 'add constraint ${check} ' + b.enum_check(c)
	}
	changes << column + if c.can_be_null { 'drop not null' } else { 'set not null' }
	value, has_default := b.default_sql(c)
	if has_default {
		changes << column + 'set default ' + value
	} else if !c.increments {
		changes << column + 'drop default'
	}
	comment := if c.has_comment { b.literal(c.its_comment) } else { 'NULL' }
	return [
		'alter table ${table} ' + changes.join(', '),
		'comment on column ${table}.${b.quote(c.name)} is ${comment}',
	]
}

fn (b &Blueprint) index_sql(index &Index) ![]string {
	table := b.quote(b.table)
	name := b.quote(index.its_name)
	keys := b.quote_all(index.columns)
	if b.mysql() {
		kind := match index.kind {
			.primary { 'primary key' }
			.unique { 'unique ' + name }
			.plain { 'index ' + name }
			.full_text { 'fulltext ' + name }
			.spatial { 'spatial index ' + name }
			.vector { 'vector index ' + name }
		}
		mut statement := 'alter table ${table} add ${kind} ${algorithm_of(index)}(${keys})'
		if index.kind == .vector {
			statement += ' distance=cosine'
		}
		return [statement + algorithm_sql(b.dialect, false, index.its_lock)]
	}
	if index.kind == .primary {
		return ['alter table ${table} add primary key (${keys})']
	}
	if b.dialect == .sqlite {
		verb := if index.kind == .unique { 'create unique index ' } else { 'create index ' }
		return ['${verb}${name} on ${table} (${keys})']
	}
	concurrently := if index.is_online { 'concurrently ' } else { '' }
	method := if index.its_algorithm != '' { ' using ' + index.its_algorithm } else { '' }
	match index.kind {
		.plain {
			return ['create index ${concurrently}${name} on ${table}${method} (${keys})']
		}
		.spatial {
			return ['create index ${concurrently}${name} on ${table} using gist (${keys})']
		}
		.vector {
			return ['create index ${concurrently}${name} on ${table} using hnsw (${keys} vector_cosine_ops)']
		}
		.full_text {
			language := db.search_language(index.its_language)!
			document := db.tsvector(b.dialect, language, index.columns)
			return ['create index ${concurrently}${name} on ${table} using gin ((${document}))']
		}
		else {}
	}
	if index.is_online || index.its_algorithm != '' {
		return [
			'create unique index ${concurrently}${name} on ${table}${method} (${keys})',
			'alter table ${table} add constraint ${name} unique using index ${name}',
		]
	}
	return ['alter table ${table} add constraint ${name} unique (${keys})']
}

fn algorithm_of(index &Index) string {
	return if index.its_algorithm == '' { '' } else { 'using ${index.its_algorithm} ' }
}

fn (b &Blueprint) foreign_key_sql(fk &ForeignKey) string {
	mut text := 'constraint ${b.quote(fk.its_name)} foreign key (${b.quote_all(fk.columns)}) references ${b.quote(fk.on)} (${b.quote_all(fk.refs)})'
	if fk.on_delete != '' {
		text += ' on delete ' + fk.on_delete
	}
	if fk.on_update != '' {
		text += ' on update ' + fk.on_update
	}
	if fk.is_deferrable && !b.mysql() {
		text += ' deferrable'
	}
	return text
}

fn (b &Blueprint) check_sql(command &Command) string {
	return 'constraint ${b.quote(command.name)} check (${command.condition})'
}

fn (b &Blueprint) column_sql(c &Column) !string {
	mut text := b.quote(c.name) + ' ' + b.column_type(c)
	default_value, found := b.default_sql(c)
	has_default := found && !c.generated()
	match b.dialect {
		.postgres {
			text += b.collate(c) + nullability(c, true)
			if has_default {
				text += ' default ' + default_value
			}
			text += b.generated_sql(c)
			if c.increments && c.kind.is_integer() && !c.changing && b.primary_key() == unsafe { nil } {
				text += ' primary key'
			}
		}
		.mysql, .mariadb {
			if c.is_unsigned && (c.kind.is_integer() || c.kind in [.float, .double, .decimal]) {
				text += ' unsigned'
			}
			if c.its_charset != '' {
				text += ' character set ' + c.its_charset
			}
			text += b.collate(c) + b.generated_sql(c) + nullability(c, !c.generated())
			if has_default {
				text += ' default ' + default_value
			}
			if c.current_update {
				text += ' on update ' + b.current_timestamp(c)
			}
			if c.is_invisible {
				text += ' invisible'
			}
			if c.increments && c.kind.is_integer() {
				if b.primary_key() != unsafe { nil } || (c.changing && !c.is_primary) {
					text += ' auto_increment'
				} else {
					text += ' auto_increment primary key'
				}
			}
			if c.has_comment {
				text += ' comment ' + b.literal(c.its_comment)
			}
			if c.placed_after != '' {
				text += ' after ' + b.quote(c.placed_after)
			}
			if c.is_first {
				text += ' first'
			}
		}
		.sqlite {
			if c.increments && c.kind.is_integer() {
				text += ' primary key autoincrement'
			}
			text += nullability(c, !c.generated())
			if has_default {
				text += ' default ' + default_value
			}
			text += b.collate(c) + b.generated_sql(c)
		}
	}
	return text
}

fn nullability(c &Column, required bool) string {
	if c.can_be_null {
		return ' null'
	}
	return if required { ' not null' } else { '' }
}

fn (b &Blueprint) collate(c &Column) string {
	if c.its_collation == '' {
		return ''
	}
	if b.dialect == .postgres {
		return ' collate ' + b.quote(c.its_collation)
	}
	return ' collate ' + b.literal(c.its_collation)
}

fn (b &Blueprint) generated_sql(c &Column) string {
	prefix := if b.dialect == .postgres { ' generated always as (' } else { ' as (' }
	if c.stored != '' {
		return prefix + c.stored + ') stored'
	}
	if c.virtual != '' && b.dialect == .postgres {
		return prefix + c.virtual + ') virtual'
	}
	if c.virtual != '' {
		return prefix + c.virtual + ')'
	}
	return ''
}

// default_sql writes a column's default, and reports whether it has one.
fn (b &Blueprint) default_sql(c &Column) (string, bool) {
	if !c.has_default && c.current {
		current := b.current_default(c)
		return current, current != ''
	}
	if !c.has_default {
		return '', false
	}
	value := c.default_value
	mut text := ''
	match value {
		db.Raw {
			return value.expr, true
		}
		bool {
			text = if value { "'1'" } else { "'0'" }
		}
		string {
			text = b.literal(value)
		}
		int {
			text = b.literal(value.str())
		}
		i64 {
			text = b.literal(value.str())
		}
		u64 {
			text = b.literal(value.str())
		}
		f64 {
			// A whole number is written without a fraction.
			text = b.literal(value.str().trim_string_right('.0'))
		}
		else {
			return '', false
		}
	}
	// MySQL takes the default of a text, JSON or binary column only as
	// an expression.
	if b.mysql() && (c.kind in [.tiny_text, .text, .medium_text, .long_text, .json, .jsonb, .binary]) {
		text = '(' + text + ')'
	}
	return text, true
}

fn (b &Blueprint) current_default(c &Column) string {
	match c.kind {
		.date {
			return if b.mysql() { '(CURDATE())' } else { 'CURRENT_DATE' }
		}
		.year {
			return match b.dialect {
				.postgres { 'EXTRACT(YEAR FROM CURRENT_DATE)' }
				.sqlite { "(CAST(strftime('%Y', 'now') AS INTEGER))" }
				.mysql, .mariadb { '(YEAR(CURDATE()))' }
			}
		}
		.date_time, .timestamp {
			return b.current_timestamp(c)
		}
		else {
			return ''
		}
	}
}

fn (b &Blueprint) current_timestamp(c &Column) string {
	if b.mysql() && c.digits > 0 {
		return 'CURRENT_TIMESTAMP(${c.digits})'
	}
	return 'CURRENT_TIMESTAMP'
}

fn (b &Blueprint) column_type(c &Column) string {
	pg := b.dialect == .postgres
	sqlite := b.dialect == .sqlite
	mysql := b.mysql()
	serial := c.increments && !c.changing
	match c.kind {
		.integer, .medium_integer {
			if pg && serial {
				return 'serial'
			}
			if pg || sqlite {
				return 'integer'
			}
			return if c.kind == .medium_integer { 'mediumint' } else { 'int' }
		}
		.big_integer {
			if pg && serial {
				return 'bigserial'
			}
			return if sqlite { 'integer' } else { 'bigint' }
		}
		.small_integer, .tiny_integer {
			if pg && serial {
				return 'smallserial'
			}
			if pg {
				return 'smallint'
			}
			if sqlite {
				return 'integer'
			}
			return if c.kind == .tiny_integer { 'tinyint' } else { 'smallint' }
		}
		.float {
			return if sqlite { 'float' } else { 'float(${c.digits})' }
		}
		.double {
			return if pg { 'double precision' } else { 'double' }
		}
		.decimal {
			return if sqlite { 'numeric' } else { 'decimal(${c.total}, ${c.places})' }
		}
		.boolean {
			return if pg { 'boolean' } else { 'tinyint(1)' }
		}
		.char {
			return if sqlite { 'varchar' } else { 'char(${c.size})' }
		}
		.string {
			return if sqlite { 'varchar' } else { 'varchar(${c.size})' }
		}
		.tiny_text {
			if pg {
				return 'varchar(255)'
			}
			return if mysql { 'tinytext' } else { 'text' }
		}
		.text {
			return 'text'
		}
		.medium_text {
			return if mysql { 'mediumtext' } else { 'text' }
		}
		.long_text {
			return if mysql { 'longtext' } else { 'text' }
		}
		.enumeration {
			if mysql {
				return 'enum(${b.enum_values(c)})'
			}
			return if pg { 'varchar(255) ' + b.enum_check(c) } else { 'varchar ' + b.enum_check(c) }
		}
		.json {
			return if sqlite { 'text' } else { 'json' }
		}
		.jsonb {
			if pg {
				return 'jsonb'
			}
			return if sqlite { 'text' } else { 'json' }
		}
		.date {
			return 'date'
		}
		.time, .time_tz {
			if pg && c.kind == .time_tz {
				return 'time(${c.digits}) with time zone'
			}
			if pg {
				return 'time(${c.digits}) without time zone'
			}
			return if mysql && c.digits > 0 { 'time(${c.digits})' } else { 'time' }
		}
		.date_time, .timestamp {
			if pg {
				return 'timestamp(${c.digits}) without time zone'
			}
			if sqlite {
				return 'datetime'
			}
			return if c.digits > 0 { 'datetime(${c.digits})' } else { 'datetime' }
		}
		.year {
			return if mysql { 'year' } else { 'integer' }
		}
		.binary {
			if pg {
				return 'bytea'
			}
			if mysql && c.size > 0 && c.is_fixed {
				return 'binary(${c.size})'
			}
			if mysql && c.size > 0 {
				return 'varbinary(${c.size})'
			}
			return 'blob'
		}
		.uuid {
			if pg {
				return 'uuid'
			}
			return if mysql { 'char(36)' } else { 'varchar' }
		}
		.ip_address {
			if pg {
				return 'inet'
			}
			return if mysql { 'varchar(45)' } else { 'varchar' }
		}
		.set {
			return 'set(${b.enum_values(c)})'
		}
		.geometry {
			return 'geometry'
		}
		.geography {
			if pg {
				return 'geography(geometry, 4326)'
			}
			if b.dialect == .mariadb {
				return 'geometry ref_system_id=4326'
			}
			return if mysql { 'geometry srid 4326' } else { 'geometry' }
		}
		.vector {
			return 'vector(${c.size})'
		}
		.mac_address {
			if pg {
				return 'macaddr'
			}
			return if mysql { 'varchar(17)' } else { 'varchar' }
		}
	}
}

fn (b &Blueprint) enum_values(c &Column) string {
	return c.values.map(b.literal(it)).join(', ')
}

fn (b &Blueprint) enum_check(c &Column) string {
	return 'check (${b.quote(c.name)} in (${b.enum_values(c)}))'
}
