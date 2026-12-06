module process

import time

// Command is a process to run, with its options resolved, as a fake and
// a test's assertions see it.
pub struct Command {
pub:
	// program is the executable's name or path, such as git; empty for a
	// shell script.
	program string
	// args are the arguments after the program, as given.
	args []string
	// script is a shell script's text, and empty for a program.
	script string
	// dir is the working directory, resolved against the base path.
	dir string
	// timeout is how long the process may run; zero has no limit.
	timeout time.Duration
	// idle_timeout is how long the process may write nothing; zero has no
	// limit.
	idle_timeout time.Duration
	// env holds the variables set with env, not the inherited ones.
	env map[string]string
	// unset_env lists the inherited variables removed with unset_env.
	unset_env []string
	// inherit_env reports whether the process inherits the application's
	// environment.
	inherit_env bool
	// input is what the process reads on its standard input.
	input string
}

// str is the command line, its words quoted for a shell (ls -la 'my
// files'), or a script as it is. Fakes match patterns against it.
pub fn (c &Command) str() string {
	if c.script != '' {
		return c.script
	}
	mut words := [quote(c.program)]
	for arg in c.args {
		words << quote(arg)
	}
	return words.join(' ')
}

// quote quotes a word for a POSIX shell when it holds anything beyond
// letters, digits and @%+=:,./-_.
fn quote(word string) string {
	if word == '' {
		return "''"
	}
	if word.runes().all(is_safe(it)) {
		return word
	}
	return "'" + word.replace("'", '\'"\'"\'') + "'"
}

fn is_safe(r rune) bool {
	return (r >= `a` && r <= `z`) || (r >= `A` && r <= `Z`) || (r >= `0` && r <= `9`)
		|| '@%+=:,./-_'.contains(r.str())
}
