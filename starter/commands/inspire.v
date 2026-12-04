module commands

import context
import rand
import laravel.console

const quotes = [
	'Simplicity is the ultimate sophistication. - Leonardo da Vinci',
	'Well begun is half done. - Aristotle',
	'Knowing is not enough; we must apply. - Johann Wolfgang von Goethe',
	'Order and simplification are the first steps toward the mastery of a subject. - Thomas Mann',
]

// Inspire prints an inspiring quote.
pub struct Inspire {}

pub fn (_ Inspire) name() string {
	return 'inspire'
}

pub fn (_ Inspire) description() string {
	return 'Display an inspiring quote'
}

pub fn (_ Inspire) run(_ context.Context, mut c console.Console) ! {
	c.line(quotes[rand.intn(quotes.len)!])
}
