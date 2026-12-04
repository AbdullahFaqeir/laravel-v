module str

import os

// testdata/pluralize_words.tsv holds words with the plural and the
// singular that go-pluralize 0.2.1 gives them: it was written by running
// that library, which is the one the Go port answers with. Each line is
// word, plural, singular.
fn test_the_inflector_answers_as_the_go_ports_library_does() {
	path := os.getenv_opt('LARAVEL_INFLECT_WORDS') or {
		os.join_path(os.dir(@FILE), 'testdata', 'pluralize_words.tsv')
	}
	lines := os.read_lines(path)!
	mut wrong := 0
	for line in lines {
		parts := line.split('\t')
		if parts.len != 3 {
			continue
		}
		many := inflector.change(parts[0], true)
		one := inflector.change(parts[0], false)
		if many != parts[1] || one != parts[2] {
			wrong++
			if wrong <= 20 {
				eprintln('${parts[0]}: plural ${many} (want ${parts[1]}), singular ${one} (want ${parts[2]})')
			}
		}
	}
	assert wrong == 0, '${wrong} of ${lines.len} words differ'
	assert lines.len > 1000
}
