module mime

import encoding.hex
import os

// The vectors are Go 1.24's http.DetectContentType on signatures, text and
// random bytes, made by tools/mime/sniff.
fn test_detect_content_type_matches_go() {
	lines := os.read_lines(os.join_path(@DIR, 'testdata', 'sniff.tsv'))!
	assert lines.len > 400
	for line in lines {
		input := hex.decode(line.all_before('\t'))!
		want := line.all_after('\t')
		assert detect_content_type(input) == want, line
	}
}
