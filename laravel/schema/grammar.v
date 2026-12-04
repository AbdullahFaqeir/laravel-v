module schema

import laravel.db

fn mysql(d db.Dialect) bool {
	return d in [.mysql, .mariadb]
}

// literal writes a string as a SQL literal.
fn literal(s string) string {
	return "'" + s.replace("'", "''") + "'"
}

fn quote_all(d db.Dialect, names []string) string {
	return names.map(db.quote(d, it)).join(', ')
}

// type_sql returns the column's type on a database.
fn (c &Column) type_sql(d db.Dialect) string {
	pg := d == .postgres
	sqlite := d == .sqlite
	my := mysql(d)
	match c.kind {
		.integer, .medium_integer {
			if pg && c.auto {
				return 'serial'
			}
			if pg || sqlite {
				return 'integer'
			}
			return if c.kind == .medium_integer { 'mediumint' } else { 'int' }
		}
		.big_integer {
			if pg && c.auto {
				return 'bigserial'
			}
			return if sqlite { 'integer' } else { 'bigint' }
		}
		.small_integer, .tiny_integer {
			if pg && c.auto {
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
			return if sqlite { 'float' } else { 'float(53)' }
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
		.fixed {
			return if sqlite { 'varchar' } else { 'char(${c.size})' }
		}
		.varchar {
			return if sqlite { 'varchar' } else { 'varchar(${c.size})' }
		}
		.tiny_text {
			if pg {
				return 'varchar(255)'
			}
			return if my { 'tinytext' } else { 'text' }
		}
		.text {
			return 'text'
		}
		.medium_text {
			return if my { 'mediumtext' } else { 'text' }
		}
		.long_text {
			return if my { 'longtext' } else { 'text' }
		}
		.enum_ {
			values := c.allowed.map(literal(it)).join(', ')
			if my {
				return 'enum(${values})'
			}
			check := 'check (${db.quote(d, c.name)} in (${values}))'
			return if pg { 'varchar(255) ${check}' } else { 'varchar ${check}' }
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
		.time {
			return if pg { 'time(0) without time zone' } else { 'time' }
		}
		.date_time, .timestamp {
			if pg {
				return 'timestamp(6) without time zone'
			}
			return if sqlite { 'datetime' } else { 'datetime(6)' }
		}
		.year {
			return if my { 'year' } else { 'integer' }
		}
		.binary {
			if pg {
				return 'bytea'
			}
			if my && c.size > 0 {
				return 'varbinary(${c.size})'
			}
			return 'blob'
		}
		.uuid {
			if pg {
				return 'uuid'
			}
			return if my { 'char(36)' } else { 'varchar' }
		}
		.ip_address {
			if pg {
				return 'inet'
			}
			return if my { 'varchar(45)' } else { 'varchar' }
		}
		.mac_address {
			if pg {
				return 'macaddr'
			}
			return if my { 'varchar(17)' } else { 'varchar' }
		}
	}
}

// default_sql returns the column's default as SQL, or '' when it has none.
fn (c &Column) default_sql(d db.Dialect) !string {
	if c.current {
		return if mysql(d) || d == .postgres { 'current_timestamp(6)' } else { 'current_timestamp' }
	}
	if !c.has_default {
		return ''
	}
	v := c.default_value
	match v {
		db.Null {
			return 'null'
		}
		db.Raw {
			return v.expr
		}
		string {
			return literal(v)
		}
		bool {
			if d == .postgres {
				return if v { 'true' } else { 'false' }
			}
			return if v { '1' } else { '0' }
		}
		int {
			return v.str()
		}
		i64 {
			return v.str()
		}
		u64 {
			return v.str()
		}
		f64 {
			return v.str()
		}
		else {
			return error('schema: the default of ${c.name} must be a string, a number, a bool or db.raw')
		}
	}
}

// sql returns the column's definition for create table and add column.
fn (c &Column) sql(d db.Dialect, has_primary bool) !string {
	mut out := db.quote(d, c.name) + ' ' + c.type_sql(d)
	default_value := c.default_sql(d)!
	null := if c.can_be_null { ' null' } else { ' not null' }
	match d {
		.postgres {
			out += null
			if default_value != '' {
				out += ' default ' + default_value
			}
			if c.auto && c.kind.is_integer() && !has_primary {
				out += ' primary key'
			}
		}
		.mysql, .mariadb {
			if c.is_unsigned && (c.kind.is_integer() || c.kind in [.float, .double, .decimal]) {
				out += ' unsigned'
			}
			out += null
			if default_value != '' {
				out += ' default ' + default_value
			}
			if c.auto && c.kind.is_integer() {
				out += if has_primary { ' auto_increment' } else { ' auto_increment primary key' }
			}
			if c.note != '' {
				out += ' comment ' + literal(c.note)
			}
		}
		.sqlite {
			if c.auto && c.kind.is_integer() {
				out += ' primary key autoincrement'
			}
			out += null
			if default_value != '' {
				out += ' default ' + default_value
			}
		}
	}
	return out
}

fn (i &Index) name_for(table string) string {
	if i.label != '' {
		return i.label
	}
	return '${table}_${i.columns.join('_')}_${i.kind}'.replace('.', '_')
}

fn (f &ForeignKey) name_for(table string) string {
	if f.label != '' {
		return f.label
	}
	return '${table}_${f.columns.join('_')}_foreign'
}

// sql returns the foreign key as a table constraint.
fn (f &ForeignKey) sql(table string, d db.Dialect) !string {
	if f.on_table == '' {
		return error('schema: the foreign key on ${f.columns.join(', ')} doesn\'t say what it references; call constrained or references')
	}
	mut out := 'constraint ${db.quote(d, f.name_for(table))} foreign key (${quote_all(d, f.columns)}) references ${db.quote(d,
		f.on_table)} (${quote_all(d, f.on_columns)})'
	if f.on_delete != '' {
		out += ' on delete ' + f.on_delete
	}
	if f.on_update != '' {
		out += ' on update ' + f.on_update
	}
	return out
}

fn (b &Blueprint) primary_index() ?&Index {
	for i in b.indexes {
		if i.kind == 'primary' {
			return i
		}
	}
	return none
}

fn (b &Blueprint) index_sql(i &Index, d db.Dialect) string {
	name := db.quote(d, i.name_for(b.table))
	unique := if i.kind == 'unique' { 'unique ' } else { '' }
	return 'create ${unique}index ${name} on ${db.quote(d, b.table)} (${quote_all(d, i.columns)})'
}

fn (b &Blueprint) comments_sql(d db.Dialect) []string {
	mut out := []string{}
	if d == .postgres {
		for c in b.columns {
			if c.note != '' {
				out << 'comment on column ${db.quote(d, b.table)}.${db.quote(d, c.name)} is ${literal(c.note)}'
			}
		}
	}
	return out
}

// create_sql returns the statements that create the table.
pub fn (b &Blueprint) create_sql(d db.Dialect) ![]string {
	if b.columns.len == 0 {
		return error('schema: the table ${b.table} needs at least one column')
	}
	primary := b.primary_index()
	has_primary := primary != none
	mut definitions := []string{}
	for c in b.columns {
		definitions << c.sql(d, has_primary)!
	}
	if p := primary {
		definitions << 'primary key (${quote_all(d, p.columns)})'
	}
	for f in b.foreigns {
		definitions << f.sql(b.table, d)!
	}
	verb := if b.is_temporary { 'create temporary table ' } else { 'create table ' }
	mut out := [verb + db.quote(d, b.table) + ' (' + definitions.join(', ') + ')']
	for i in b.indexes {
		if i.kind != 'primary' {
			out << b.index_sql(i, d)
		}
	}
	out << b.comments_sql(d)
	return out
}

// alter_sql returns the statements that change a table that exists.
pub fn (b &Blueprint) alter_sql(d db.Dialect) ![]string {
	table := db.quote(d, b.table)
	mut out := []string{}
	for pair in b.renamed {
		out << 'alter table ${table} rename column ${db.quote(d, pair[0])} to ${db.quote(d,
			pair[1])}'
	}
	for name in b.dropped_foreigns {
		match d {
			.postgres {
				out << 'alter table ${table} drop constraint ${db.quote(d, name)}'
			}
			.mysql, .mariadb {
				out << 'alter table ${table} drop foreign key ${db.quote(d, name)}'
			}
			.sqlite {
				return error("schema: SQLite can't drop a foreign key from a table in place; create a new table and copy the rows")
			}
		}
	}
	for name in b.dropped_indexes {
		out << if mysql(d) {
			'alter table ${table} drop index ${db.quote(d, name)}'
		} else {
			'drop index ${db.quote(d, name)}'
		}
	}
	for name in b.dropped {
		out << 'alter table ${table} drop column ${db.quote(d, name)}'
	}
	for c in b.columns {
		if c.auto && d == .sqlite {
			return error("schema: SQLite can't add an auto-incrementing column to a table that exists")
		}
		out << 'alter table ${table} add column ' + c.sql(d, true)!
	}
	for i in b.indexes {
		if i.kind == 'primary' {
			if d == .sqlite {
				return error("schema: SQLite can't add a primary key to a table that exists")
			}
			out << 'alter table ${table} add primary key (${quote_all(d, i.columns)})'
		} else {
			out << b.index_sql(i, d)
		}
	}
	for f in b.foreigns {
		if d == .sqlite {
			return error("schema: SQLite can't add a foreign key to a table that exists; define it when you create the table")
		}
		out << 'alter table ${table} add ' + f.sql(b.table, d)!
	}
	out << b.comments_sql(d)
	return out
}
