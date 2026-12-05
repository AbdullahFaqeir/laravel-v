module config

import laravel.log

// Log holds the application's logging configuration, as the Go port's
// config.Log.
pub struct Log {
pub mut:
	// level is the lowest level written unless a channel or package says
	// otherwise, from LOG_LEVEL: debug, info, warning or error; warn is
	// warning, notice is info, and critical, alert and emergency are error.
	level log.Level = log.level_info
	// levels overrides level for packages, from entries of LOG_LEVEL such
	// as "info,sms=debug".
	levels map[string]log.Level
	// format is text or json, from LOG_FORMAT, unless a channel has its own.
	format string = 'text'
	// channels are where logs go, from the comma-separated LOG_CHANNEL:
	// stderr, stdout, daily and laravel-cloud-socket.
	channels []LogChannel = [LogChannel{
		name: 'stderr'
	}]
	// days is how many days of files the daily channel keeps, from
	// LOG_DAILY_DAYS; 0 keeps them all.
	days int = 14
}

// LogChannel is one place logs go.
pub struct LogChannel {
pub mut:
	// name is stderr, stdout, daily (a file a day in storage/logs, such
	// as laravel-2026-11-12.log) or laravel-cloud-socket.
	name string
	// level is the channel's lowest level, from LOG_<NAME>_LEVEL such as
	// LOG_DAILY_LEVEL; none uses Log.level.
	level ?log.Level
	// format is text or json, from LOG_<NAME>_FORMAT; empty uses
	// Log.format.
	format string
}

fn log_from_env(mut env Env) Log {
	names := env.value('LOG_CHANNEL', ['stderr'], parse_log_channels)
	mut channels := []LogChannel{}
	for name in names {
		prefix := 'LOG_' + name.replace('-', '_').to_upper()
		mut channel := LogChannel{
			name:   name
			format: env.value(prefix + '_FORMAT', '', parse_log_format)
		}
		if _ := env.lookup(prefix + '_LEVEL') {
			channel.level = env.value(prefix + '_LEVEL', log.level_info, parse_log_level)
		}
		channels << channel
	}
	spec := env.value('LOG_LEVEL', ParsedLevels{
		base: log.level_info
	}, parse_log_levels)
	return Log{
		level:    spec.base
		levels:   spec.packages
		format:   env.value('LOG_FORMAT', 'text', parse_log_format)
		channels: channels
		days:     env.value('LOG_DAILY_DAYS', 14, parse_count)
	}
}

struct ParsedLevels {
	base     log.Level
	packages map[string]log.Level
}

const err_level = "isn't a log level: debug, info, warning, or error"

const err_channels = "isn't a list of the log channels stderr, stdout, daily, and laravel-cloud-socket"

fn parse_log_levels(value string) !ParsedLevels {
	mut base := log.level_info
	mut packages := map[string]log.Level{}
	mut base_set := false
	for given in value.split(',') {
		part := given.trim_space()
		if part == '' {
			continue
		}
		if part.contains('=') {
			pkg := part.all_before('=').trim_space()
			if pkg == '' {
				return error(err_level)
			}
			packages[pkg] = parse_log_level(part.all_after('=').trim_space())!
			continue
		}
		if base_set {
			return error(err_level)
		}
		base = parse_log_level(part)!
		base_set = true
	}
	if !base_set && packages.len == 0 {
		return error(err_level)
	}
	return ParsedLevels{
		base:     base
		packages: packages
	}
}

fn parse_log_channels(value string) ![]string {
	mut names := []string{}
	for given in value.split(',') {
		name := given.trim_space().to_lower()
		if name == '' {
			continue
		}
		if name !in ['stderr', 'stdout', 'daily', 'laravel-cloud-socket'] {
			return error(err_channels)
		}
		if name in names {
			return error('lists ${name} twice')
		}
		names << name
	}
	if names.len == 0 {
		return error(err_channels)
	}
	return names
}

// parse_log_level reads slog's level names and Laravel's, which has more
// levels than slog.
pub fn parse_log_level(value string) !log.Level {
	return match value.to_lower() {
		'debug' { log.level_debug }
		'info', 'notice' { log.level_info }
		'warn', 'warning' { log.level_warn }
		'error', 'critical', 'alert', 'emergency' { log.level_error }
		else { error(err_level) }
	}
}

fn parse_log_format(value string) !string {
	format := value.to_lower()
	if format in ['text', 'json'] {
		return format
	}
	return error("isn't text or json")
}

// LaravelCloud holds what Laravel Cloud gives the application.
pub struct LaravelCloud {
pub mut:
	// socket is where the laravel-cloud-socket log channel writes, from
	// LARAVEL_CLOUD_LOG_SOCKET: unix:///path or tcp://host:port.
	socket string = 'unix:///tmp/cloud-init.sock'
}
