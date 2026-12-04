module db

// FullText is a full-text search of one or more columns. The columns need
// a full-text index on MySQL and MariaDB, and should have one on
// PostgreSQL: see the schema builder's full_text.
//
//	search := db.FullText{
//		columns: ['title', 'body']
//		terms:   r.query('q') or { '' }
//	}
//	posts := db.table('posts').where_full_text(search).order_by_relevance(search).get[Post](r)!
pub struct FullText {
pub:
	// columns are the columns to search.
	columns []string
	// terms is what to search for, as the person typed it. It is bound,
	// never read as SQL.
	terms string
	// mode is how the terms are read.
	mode SearchMode
	// language is the PostgreSQL text search configuration that reads
	// the columns, which is english when you name none. MySQL and
	// MariaDB ignore it.
	language string
}

// SearchMode is how a full-text search reads its terms.
pub enum SearchMode {
	// natural_language matches rows that have the words, on every database.
	natural_language
	// phrase matches the words next to each other, in order. PostgreSQL.
	phrase
	// web_search reads quotes, or and - as a search engine does. PostgreSQL.
	web_search
	// boolean reads +, - and * operators. MySQL and MariaDB.
	boolean
	// expanded searches again with words from the best matches. MySQL
	// and MariaDB.
	expanded
}

// where_full_text keeps rows whose columns match a full-text search.
// SQLite has no full-text search that works on plain tables, so the query
// fails there.
pub fn (q Query) where_full_text(search FullText) Query {
	return q.custom('and', fn [search] (dialect Dialect) !Expr {
		return Expr{
			sql:  search_sql(dialect, search, false)!
			args: [Value(search.terms)]
		}
	})
}

// order_by_relevance sorts rows by how well they match a full-text
// search, best first.
pub fn (q Query) order_by_relevance(search FullText) Query {
	return q.ordered(Order{
		build: fn [search] (dialect Dialect) !Expr {
			return Expr{
				sql:  search_sql(dialect, search, true)! + ' desc'
				args: [Value(search.terms)]
			}
		}
	})
}

fn search_sql(dialect Dialect, search FullText, relevance bool) !string {
	if search.columns.len == 0 {
		return error('db: a full-text search needs at least one column')
	}
	match dialect {
		.postgres {
			function := match search.mode {
				.natural_language { 'plainto_tsquery' }
				.phrase { 'phraseto_tsquery' }
				.web_search { 'websearch_to_tsquery' }
				else { '' }
			}
			if function == '' {
				return mode_error(search.mode, dialect)
			}
			language := search_language(search.language)!
			document := tsvector(dialect, language, search.columns)
			query := "${function}('${language}', ?)"
			if relevance {
				return 'ts_rank(${document}, ${query})'
			}
			return '(${document}) @@ ${query}'
		}
		.mysql, .mariadb {
			mode := match search.mode {
				.natural_language { ' in natural language mode' }
				.boolean { ' in boolean mode' }
				.expanded { ' in natural language mode with query expansion' }
				else { '' }
			}
			if mode == '' {
				return mode_error(search.mode, dialect)
			}
			return 'match (${quote_all(dialect, search.columns)}) against (?${mode})'
		}
		.sqlite {
			return error('db: full-text search runs on PostgreSQL, MySQL, and MariaDB, not SQLite')
		}
	}
}

// tsvector writes the PostgreSQL text search vector of columns, which a
// full-text index and a search must write the same way.
pub fn tsvector(dialect Dialect, language string, columns []string) string {
	return columns.map("to_tsvector('${language}', coalesce(${quote(dialect, it)}, ''))").join(' || ')
}

// search_language checks the name of a PostgreSQL text search
// configuration, which is written into the statement.
pub fn search_language(language string) !string {
	if language == '' {
		return 'english'
	}
	if !valid_key(language) || language.contains('-') {
		return error('db: "${language}" isn\'t a text search configuration\'s name: use letters, digits, and _')
	}
	return language
}

fn mode_error(mode SearchMode, dialect Dialect) IError {
	runs := if mode in [.boolean, .expanded] { 'MySQL and MariaDB' } else { 'PostgreSQL' }
	return error('db: the ${mode} search mode runs on ${runs}, not ${dialect}')
}
