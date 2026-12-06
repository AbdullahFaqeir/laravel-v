module search

import laravel.db

// SearchFilter is a condition that a search's documents pass, which
// SearchBuilder.where_eq and the other where methods add: the document's
// column compares with value by op, or, with .in_list and .not_in_list,
// equals one of values, or none of them. A search keeps the documents
// that pass every one of its filters. An engine receives each value as
// documents hold it, such as a time as Unix seconds.
pub struct SearchFilter {
pub:
	column string
	op     FilterOp
	// value is what a comparison compares column with.
	value db.Value = db.null
	// values are what .in_list and .not_in_list compare column with.
	values []db.Value
}

// FilterOp is a SearchFilter's operator.
pub enum FilterOp {
	equal
	not_equal
	less
	less_or_equal
	greater
	greater_or_equal
	in_list
	not_in_list
}

// str returns the operator as SQL writes it, such as <= or not in.
pub fn (op FilterOp) str() string {
	return match op {
		.equal { '=' }
		.not_equal { '!=' }
		.less { '<' }
		.less_or_equal { '<=' }
		.greater { '>' }
		.greater_or_equal { '>=' }
		.in_list { 'in' }
		.not_in_list { 'not in' }
	}
}

// indexed returns f with its values as documents hold them, such as a
// time as Unix seconds.
fn indexed(f SearchFilter) SearchFilter {
	return SearchFilter{
		column: f.column
		op:     f.op
		value:  index_value(f.value)
		values: f.values.map(index_value(it))
	}
}
