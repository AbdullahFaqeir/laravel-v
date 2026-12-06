module commands

import laravel.console

// all are the application's commands.
pub fn all() []console.Command {
	return [
		console.Command(Inspire{}),
	]
}
