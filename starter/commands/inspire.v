module commands

import context
import laravel.console
import laravel.inspiring

// Inspire prints an inspiring quote.
pub struct Inspire {}

pub fn (_ Inspire) name() string {
	return 'inspire'
}

pub fn (_ Inspire) description() string {
	return 'Display an inspiring quote'
}

pub fn (_ Inspire) run(_ context.Context, mut c console.Console) ! {
	c.line(inspiring.quote())
}
