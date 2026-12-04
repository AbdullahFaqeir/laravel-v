module config

import os

fn test_dotenv_parsing() {
	vars := parse_dotenv('# comment
APP_NAME="My App"
export APP_ENV=local
APP_DEBUG=true # trailing comment
QUOTED=\'a # not a comment\'
ESCAPED="line\\nnext \\"q\\""
EMPTY=
')!
	assert vars['APP_NAME'] == 'My App'
	assert vars['APP_ENV'] == 'local'
	assert vars['APP_DEBUG'] == 'true'
	assert vars['QUOTED'] == 'a # not a comment'
	assert vars['ESCAPED'] == 'line\nnext "q"'
	assert vars['EMPTY'] == ''
}

fn test_dotenv_errors_name_the_line() {
	parse_dotenv('GOOD=1\nnot a pair\n') or {
		assert err.msg() == 'line 2: expected KEY=VALUE'
		return
	}
	assert false
}

fn test_invalid_values_fall_back_and_are_all_reported() {
	mut env := new_env({
		'APP_DEBUG':   'maybe'
		'SERVER_PORT': '99999'
		'APP_NAME':    '(null)'
	})
	cfg := from_env(mut env)
	assert cfg.app.debug == false
	assert cfg.server.port == 8000
	assert cfg.app.env == production
	assert cfg.app.name == 'Laravel'
	assert env.problems() == [
		'config: APP_DEBUG is set to "maybe", which isn\'t true or false',
		'config: SERVER_PORT is set to "99999", which isn\'t a port between 1 and 65535',
	]
}

fn test_app_env_may_be_any_name() {
	mut env := new_env({
		'APP_ENV': 'staging'
	})
	cfg := from_env(mut env)
	assert cfg.app.env == 'staging'
	assert !cfg.is_local() && !cfg.is_production()
	assert env.problems() == []
}

fn test_dotenv_expands_variables_like_the_official_example() {
	vars := parse_dotenv('APP_NAME=Laravel
MAIL_FROM_NAME="\${APP_NAME}"
VITE_APP_NAME=\${APP_NAME}-web
SHORT=\$APP_NAME
LITERAL=\'\${APP_NAME}\'
PRICE="costs \\\$5"
UNSET="[\${LV_DOTENV_SURELY_UNSET}]"
')!
	assert vars['MAIL_FROM_NAME'] == 'Laravel'
	assert vars['VITE_APP_NAME'] == 'Laravel-web'
	assert vars['SHORT'] == 'Laravel'
	assert vars['LITERAL'] == '\${APP_NAME}'
	assert vars['PRICE'] == 'costs \$5'
	assert vars['UNSET'] == '[]'
}

fn test_dotenv_escapes_and_multiline_values() {
	vars := parse_dotenv('WIN_PATH="C:\\\\new\\\\table"
KEY="-----BEGIN-----
line two
-----END-----"
AFTER=yes
QUOTE="say \\"hi\\"" # trailing comment
')!
	assert vars['WIN_PATH'] == 'C:\\new\\table'
	assert vars['KEY'] == '-----BEGIN-----\nline two\n-----END-----'
	assert vars['AFTER'] == 'yes'
	assert vars['QUOTE'] == 'say "hi"'
	parse_dotenv('A="open\nB=2\n') or {
		assert err.msg() == 'line 1: unterminated double quote'
		return
	}
	assert false
}

fn test_required_and_typed_reads() {
	mut env := new_env({
		'COUNT': '42'
		'HOSTS': ' a, ,b '
	})
	assert env.int('COUNT', 0) == 42
	assert env.list('HOSTS') == ['a', 'b']
	assert env.require('STRIPE_KEY') == ''
	assert env.problems() == ['config: STRIPE_KEY is required']
}

fn test_process_environment_overrides_dotenv() {
	dir := os.join_path(os.temp_dir(), 'lv_env_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, '.env'), 'LV_TEST_A=from_file\nLV_TEST_B=from_file\n')!
	os.setenv('LV_TEST_B', 'from_process', true)
	env := read_env(dir)
	assert env.string('LV_TEST_A', '') == 'from_file'
	assert env.string('LV_TEST_B', '') == 'from_process'
	// dotenv() is what the file set, for exporting to the process
	assert env.dotenv() == {
		'LV_TEST_A': 'from_file'
		'LV_TEST_B': 'from_file'
	}
	os.unsetenv('LV_TEST_B')
}
