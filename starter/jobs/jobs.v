// Module jobs holds the application's queued jobs.
module jobs

import laravel.queue

// all are the application's job types. The queue runs only the types it
// lists.
pub fn all() []queue.Definition {
	return [
	]
}
