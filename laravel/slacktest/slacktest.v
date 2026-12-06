// Module slacktest replaces an application's Slack posts with a Fake that
// records them, after the Go port's slacktest:
//
//	posts := slacktest.new(client.context())
//
//	client.post('/deploys', form)
//
//	posts.assert_sent(fn (post slack.Post) bool {
//		return post.route.channel == 'C0123' && post.message.text.contains('deployed')
//	})
//
// Messages are still checked, so one Slack would refuse fails as it would
// in production. An action's responses are recorded too, with their
// Response. A failed assertion panics with its message, which fails the
// test.
module slacktest

import context
import sync
import laravel.slack

// Fake records what an application posts to Slack, for one test. new makes
// and installs one. It may be used from several threads.
@[heap]
pub struct Fake {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	posts  []slack.Post
	report fn (message string) = unsafe { nil }
}

// new installs a fake on the application that ctx carries, such as a test
// client's context, and returns it. It panics when ctx carries no
// application, or the application has a fake already.
pub fn new(ctx context.Context) &Fake {
	mut bot := slack.bot_of(ctx) or {
		panic('slacktest: new needs the context of an application, such as client.context()')
	}
	mut f := &Fake{}
	if !bot.fake(slack.Recorder(f)) {
		panic('slacktest: the application already has a Slack fake; keep the fake that new returned the first time, and assert on it')
	}
	return f
}

// record keeps a post.
pub fn (mut f Fake) record(post slack.Post) {
	f.mu.lock()
	f.posts << post
	f.mu.unlock()
}

// report_to makes failed assertions call report with their message, in
// place of panicking.
pub fn (mut f Fake) report_to(report fn (message string)) {
	f.report = report
}

// sent returns what was posted, in order.
pub fn (f &Fake) sent() []slack.Post {
	mut m := f.mu
	m.lock()
	defer {
		m.unlock()
	}
	return f.posts.clone()
}

// assert_sent fails unless a post matches.
pub fn (f &Fake) assert_sent(match_ fn (post slack.Post) bool) {
	for post in f.sent() {
		if match_(post) {
			return
		}
	}
	f.fail('slacktest: expected a matching Slack message to be posted, but none was. Posted:\n${describe(f.sent())}')
}

// assert_sent_times fails unless count messages were posted.
pub fn (f &Fake) assert_sent_times(count int) {
	sent := f.sent()
	if sent.len != count {
		f.fail('slacktest: expected ${count} Slack messages to be posted, but ${sent.len} were. Posted:\n${describe(sent)}')
	}
}

// assert_nothing_sent fails if anything was posted.
pub fn (f &Fake) assert_nothing_sent() {
	sent := f.sent()
	if sent.len > 0 {
		f.fail('slacktest: expected no Slack message, but ${sent.len} were posted:\n${describe(sent)}')
	}
}

fn (f &Fake) fail(message string) {
	if f.report != unsafe { nil } {
		f.report(message)
		return
	}
	panic(message)
}

fn describe(posts []slack.Post) string {
	if posts.len == 0 {
		return '  (nothing)'
	}
	mut lines := []string{}
	for post in posts {
		if post.response != .posted {
			lines << '  ${post.response} in ${post.route.channel}: ${go_quote(post.message.text)}'
			continue
		}
		lines << '  to ${post.route}: ${go_quote(post.message.text)}'
	}
	return lines.join('\n')
}

fn go_quote(s string) string {
	mut out := []u8{cap: s.len + 2}
	out << `"`
	for c in s.bytes() {
		match c {
			`"`, `\\` {
				out << `\\`
				out << c
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			else {
				out << c
			}
		}
	}
	out << `"`
	return out.bytestr()
}
