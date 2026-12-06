module inspiring

// The Go port's inspiring_test.go.

fn test_quote_returns_a_built_in_quote() {
	all := quotes()
	assert all.len > 0
	assert quote() in all
}

fn test_quotes_returns_a_copy() {
	mut first := quotes()
	original := first[0]
	first[0] = 'changed'
	assert quotes()[0] == original
}
