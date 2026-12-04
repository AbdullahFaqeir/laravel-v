module main

import bootstrap
import laravel

fn main() {
	laravel.run(bootstrap.options())
}
