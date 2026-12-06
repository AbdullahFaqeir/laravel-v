module commands

import laravel.schedule

// scheduled lists the application's scheduled tasks, which
// `v run . schedule:run` runs when they are due: run it every minute from
// cron, or `v run . schedule:work` in the foreground.
pub fn scheduled(mut s schedule.Schedule) {
	s.command('inspire').hourly()
}
