// Module inspiring holds a collection of inspiring quotes, for console
// commands and examples, after the Go port's inspiring package:
//
//	println(inspiring.quote())
module inspiring

import rand

// quote returns a quote of the collection, chosen at random.
pub fn quote() string {
	return quotes_list[rand.intn(quotes_list.len) or { 0 }]
}

// quotes returns a copy of every quote of the collection.
pub fn quotes() []string {
	return quotes_list.clone()
}

const quotes_list = [
	'Act only according to that maxim whereby you can, at the same time, will that it should become a universal law. - Immanuel Kant',
	'An unexamined life is not worth living. - Socrates',
	'Be present above all else. - Naval Ravikant',
	'Do what you can, with what you have, where you are. - Theodore Roosevelt',
	'He who is contented is rich. - Laozi',
	"I have not failed. I've just found 10,000 ways that won't work. - Thomas Edison",
	'It always seems impossible until it is done. - Nelson Mandela',
	'It is never too late to be what you might have been. - George Eliot',
	'Knowing is not enough; we must apply. Being willing is not enough; we must do. - Leonardo da Vinci',
	'Live as if you were to die tomorrow. Learn as if you were to live forever. - Mahatma Gandhi',
	'Make it work, make it right, make it fast. - Kent Beck',
	'No surplus words or unnecessary actions. - Marcus Aurelius',
	'Nothing worth having comes easy. - Theodore Roosevelt',
	'Simplicity is the ultimate sophistication. - Leonardo da Vinci',
	'Smile, breathe, and go slowly. - Thich Nhat Hanh',
	'The best way to predict the future is to invent it. - Alan Kay',
	'The only way to do great work is to love what you do. - Steve Jobs',
	'Very little is needed to make a happy life. - Marcus Aurelius',
	'Waste no more time arguing what a good man should be, be one. - Marcus Aurelius',
	'Well begun is half done. - Aristotle',
]
