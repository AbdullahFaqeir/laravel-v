module terminal

import os

// From the Go port's internal/terminal/table_test.go.
fn test_a_table_wraps_all_but_its_first_column_to_the_width() {
	headers := ['Task', 'Schedule', 'Command']
	rows := [
		['reports:generate', '0 6 * * *', 'app reports:generate --format=pdf --to=finance'],
		['prune', '* * * * *', 'app prune'],
	]
	// At 50 columns, Task (16) and Schedule (9) fit with their gaps (4), so
	// Command gets the 21 columns left and wraps between words.
	mut want := '' + 'Task              Schedule   Command\n' +
		'reports:generate  0 6 * * *  app reports:generate\n' +
		'                             --format=pdf\n' + '                             --to=finance\n' +
		'prune             * * * * *  app prune\n'
	assert table(headers, rows, .plain, 50) == want
	// Narrower than the first column, the table keeps the first column
	// whole and gives each other column the narrowest width.
	want = '' + 'Task              Schedule  Command\n' + 'reports:generate  0 6 * *   app repo\n' +
		'                  *         rts:gene\n' + '                            rate --f\n' +
		'                            ormat=pd\n' + '                            f --to=f\n' +
		'                            inance\n'
	assert table(headers, rows[..1], .plain, 20) == want
	assert table(headers, rows, .plain, 0) == 'Task              Schedule   Command\n' +
		'reports:generate  0 6 * * *  app reports:generate --format=pdf --to=finance\n' +
		'prune             * * * * *  app prune\n'
}

fn test_a_boxed_table_keeps_painted_cells_whole() {
	rows := [
		[Tone.success.paint('Completed', .rgb), 'the import finished after reading every row'],
	]
	want := '' + '┌───────────┬──────────────────┐\n' + '│ Status    ┆ Note             │\n' +
		'╞═══════════╪══════════════════╡\n' +
		'│ \x1b[38;2;0;212;146mCompleted\x1b[0m ┆ the import       │\n' +
		'│           ┆ finished after   │\n' + '│           ┆ reading every    │\n' +
		'│           ┆ row              │\n' + '└───────────┴──────────────────┘\n'
	assert boxed(['Status', 'Note'], rows, 32) == want
}

fn test_tables_handle_empty_headers_and_jagged_rows() {
	assert table([]string{}, [][]string{}, .plain, 0) == ''
	assert boxed([]string{}, [][]string{}, 0) == ''
	assert table(['A', 'B'], [['1'], ['2', '3', '4']], .plain, 0) == 'A  B\n1\n2  3\n'
	want_boxed := '' + '┌───┬───┐\n' + '│ A ┆ B │\n' + '╞═══╪═══╡\n' + '│ 1 ┆   │\n' +
		'│ 2 ┆ 3 │\n' + '└───┴───┘\n'
	assert boxed(['A', 'B'], [['1'], ['2', '3', '4']], 0) == want_boxed
}

fn test_dev_null_is_not_a_terminal() {
	os.setenv('TERM', 'xterm-256color', true)
	os.setenv('COLORTERM', 'truecolor', true)
	os.unsetenv('NO_COLOR')
	mut null := os.open_file(os.path_devnull, 'r+')!
	defer {
		null.close()
	}
	assert !writer_is_terminal(null)
	assert writer_colors(null) == .plain
}
