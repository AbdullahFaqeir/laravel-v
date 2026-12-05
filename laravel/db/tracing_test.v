module db

import os
import x.json2

// Ported from the Go port's db/tracing_test.go and
// internal/telemetry/sql_test.go: the cases and what Go returns for them
// are in testdata/tracing.jsonl, written by Go.

fn test_statement_target_and_sanitize_sql_agree_with_go() {
	mut targets := 0
	mut sanitized := 0
	for line in os.read_lines(os.join_path(@DIR, 'testdata', 'tracing.jsonl'))! {
		v := json2.decode[[]json2.Any](line)!
		if v[0].str() == 'target' {
			op, collection := statement_target(v[1].str())
			assert op == v[2].str(), v[1].str()
			assert collection == v[3].str(), v[1].str()
			assert span_name(op, collection, 'postgresql') == v[4].str(), v[1].str()
			targets++
		} else {
			got, ok := sanitize_sql(v[1].str(), v[2].bool())
			assert got == v[3].str(), v[1].str()
			assert ok == v[4].bool(), v[1].str()
			sanitized++
		}
	}
	assert targets == 26 && sanitized == 8
}
