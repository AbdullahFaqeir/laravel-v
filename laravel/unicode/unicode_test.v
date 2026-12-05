module unicode

// The expected values come from the unicode package of Go 1.27.

fn test_letters_added_after_unicode_15() {
	assert to_lower(0x1C89) == 0x1C8A && to_upper(0x1C8A) == 0x1C89
	assert to_lower(0xA7CB) == 0x0264 && to_lower(0xA7DC) == 0x019B
	assert to_lower(0x10D50) == 0x10D70 && to_upper(0x10D70) == 0x10D50
	assert is_letter(0x10D50) && is_separator(` `) && !is_separator(`a`)
}

fn test_classes() {
	assert is_letter(`é`) && !is_letter(`1`) && is_number(`٣`) && is_mark(0x301)
	assert is_upper(`Ä`) && is_lower(`ß`) && is_title(0x1C5)
	assert is_punct(`!`) && is_symbol(`€`) && is_control(0x85) && !is_control(0x2028)
	assert to_upper(`ß`) == `ß` && to_lower(0x130) == `i` && to_upper(0x1C6) == 0x1C4
}
