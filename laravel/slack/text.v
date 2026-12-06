module slack

import time

// Slack's mrkdwn is the markup of a message's text: *bold*, _italic_,
// `code`, and <...> for links, mentions and dates. Text from people goes
// through escape, so a name like <!channel> doesn't ping a channel:
//
//	text := '*${slack.escape(user.name)}* replied to ${slack.mention(user.slack_id)}'

// escape escapes text for mrkdwn: &, < and >, which Slack reads as
// markup.
pub fn escape(text string) string {
	return text.replace_each(['&', '&amp;', '<', '&lt;', '>', '&gt;'])
}

// mention mentions a Slack user by their ID, such as U0123ABCD.
pub fn mention(user_id string) string {
	return '<@' + link_part(user_id) + '>'
}

// link links url with label, which is escaped.
pub fn link(url string, label string) string {
	return '<' + link_part(url) + '|' + escape(label) + '>'
}

// date shows t in each reader's own time zone, such as "Oct 30 at 11:05
// AM", falling back to the time in UTC.
pub fn date(t time.Time) string {
	u := t.unix()
	utc := time.unix(u)
	return '<!date^${u}^{date_short_pretty} at {time}|${utc.year:04d}-${utc.month:02d}-${utc.day:02d} ${utc.hour:02d}:${utc.minute:02d} UTC>'
}

// link_part escapes the characters that would end a link's part.
fn link_part(value string) string {
	return value.replace_each(['|', '%7C', '<', '%3C', '>', '%3E'])
}
