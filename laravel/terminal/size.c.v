module terminal

import term as _

// terminal_width returns how many columns wide the terminal a file
// descriptor writes to is, as Go's x/term GetSize reads it, or 0.
fn terminal_width(fd int) int {
	w := C.winsize{}
	if unsafe { C.ioctl(fd, u64(C.TIOCGWINSZ), &w) } != 0 {
		return 0
	}
	return int(w.ws_col)
}
