module config

import os
import time
import laravel.log
import laravel.lottery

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

// The log parts of the Go port's config tests.
fn test_log_configuration_defaults() {
	mut env := new_env(map[string]string{})
	cfg := from_env(mut env)
	assert cfg.log.level == log.level_info
	assert cfg.log.format == 'text'
	assert cfg.log.channels.len == 1 && cfg.log.channels[0].name == 'stderr'
	assert cfg.log.channels[0].level == none
	assert cfg.log.days == 14
	assert env.problems() == []
}

fn test_log_configuration_from_the_environment() {
	mut env := new_env({
		'LOG_LEVEL':         'warning'
		'LOG_FORMAT':        'JSON'
		'LOG_CHANNEL':       'Daily, stdout,'
		'LOG_DAILY_LEVEL':   'error'
		'LOG_STDOUT_FORMAT': 'Text'
		'LOG_STDERR_LEVEL':  'debug'
		'LOG_DAILY_DAYS':    '30'
	})
	cfg := from_env(mut env)
	assert env.problems() == []
	assert cfg.log.level == log.level_warn
	assert cfg.log.format == 'json'
	assert cfg.log.days == 30
	assert cfg.log.channels.map(it.name) == ['daily', 'stdout']
	assert cfg.log.channels[0].level or { 0 } == log.level_error
	assert cfg.log.channels[0].format == ''
	assert cfg.log.channels[1].level == none
	assert cfg.log.channels[1].format == 'text'
}

// TestLogLevelParsesPackageOverrides.
fn test_log_level_parses_package_overrides() {
	mut env := new_env({
		'LOG_LEVEL': 'warning,sms=debug,app/orders=info'
	})
	cfg := from_env(mut env)
	assert env.problems() == []
	assert cfg.log.level == log.level_warn
	assert cfg.log.levels['sms'] or { 99 } == log.level_debug
	assert cfg.log.levels['app/orders'] or { 99 } == log.level_info
	mut only := new_env({
		'LOG_LEVEL': 'sms=debug'
	})
	cfg_only := from_env(mut only)
	assert only.problems() == []
	assert cfg_only.log.level == log.level_info
	assert cfg_only.log.levels['sms'] or { 99 } == log.level_debug
}

fn test_invalid_log_settings_are_reported() {
	mut env := new_env({
		'LOG_LEVEL':   'verbose'
		'LOG_CHANNEL': 'stderr,slack'
	})
	from_env(mut env)
	problems := env.problems()
	assert 'config: LOG_LEVEL is set to "verbose", which isn\'t a log level: debug, info, warning, or error' in problems
	assert 'config: LOG_CHANNEL is set to "stderr,slack", which isn\'t a list of the log channels stderr, stdout, daily, and laravel-cloud-socket' in problems
}

// The session parts of the Go port's config tests.
fn test_session_configuration_from_the_environment() {
	mut defaults := new_env(map[string]string{})
	d := from_env(mut defaults).session
	assert d.driver == 'cookie' && d.table == 'sessions' && d.cookie == 'laravel_session'
	assert d.lifetime == 120 * time.minute && d.path == '/' && d.http_only
	assert d.secure == .auto && d.same_site == .lax && d.lottery == lottery.odds(2, 100)
	mut env := new_env({
		'APP_NAME':                'Café Orders (EU)'
		'SESSION_DRIVER':          'File'
		'SESSION_CONNECTION':      'sessions'
		'SESSION_TABLE':           'web_sessions'
		'SESSION_LIFETIME':        '30'
		'SESSION_EXPIRE_ON_CLOSE': 'yes'
		'SESSION_ENCRYPT':         '1'
		'SESSION_PATH':            '/app'
		'SESSION_DOMAIN':          '.orders.test'
		'SESSION_SECURE_COOKIE':   'false'
		'SESSION_HTTP_ONLY':       'off'
		'SESSION_SAME_SITE':       'Strict'
	})
	s := from_env(mut env).session
	assert env.problems() == []
	assert s.driver == 'file' && s.connection == 'sessions' && s.table == 'web_sessions'
	assert s.lifetime == 30 * time.minute && s.expire_on_close && s.encrypt
	assert s.cookie == 'caf_orders_eu_session' && s.path == '/app' && s.domain == '.orders.test'
	assert s.secure == .never && !s.http_only && s.same_site == .strict
}

fn test_the_sqs_and_cloud_connections_from_the_environment() {
	mut env := new_env({
		'AWS_DEFAULT_REGION':                  'eu-west-1'
		'AWS_ACCESS_KEY_ID':                   'AKID'
		'AWS_SECRET_ACCESS_KEY':               'secret'
		'SQS_PREFIX':                          'https://sqs.eu-west-1.amazonaws.com/123456789012'
		'SQS_SUFFIX':                          '-production'
		'SQS_QUEUE':                           'emails'
		'SQS_OVERFLOW_ENABLED':                'true'
		'CLOUD_QUEUE_OVERFLOW_ENABLED':        'true'
		'LARAVEL_CLOUD_LOG_SOCKET':            'unix:///run/cloud-events.sock'
		'LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG': '{"driver":"cloud","connection":{"driver":"sqs","region":"us-east-2",
			"prefix":"https://sqs.us-east-2.amazonaws.com/1234567","suffix":"-env-8280","queue":"default"},
			"queues":{"default":{},"emails":{}},"agent":{"enabled":true}}'
	})
	queues := from_env(mut env).queue.connections
	assert env.problems() == []
	assert queues['sqs'] or { QueueConnection{} } == QueueConnection{
		driver: 'sqs'
		queue:  'emails'
		sqs:    SQS{
			region:      'eu-west-1'
			prefix:      'https://sqs.eu-west-1.amazonaws.com/123456789012'
			suffix:      '-production'
			credentials: AWSCredentials{
				access_key_id:     'AKID'
				secret_access_key: 'secret'
			}
			overflow:    true
		}
	}
	assert queues['cloud'] or { QueueConnection{} } == QueueConnection{
		driver: 'cloud'
		queue:  'default'
		sqs:    SQS{
			region:   'us-east-2'
			prefix:   'https://sqs.us-east-2.amazonaws.com/1234567'
			suffix:   '-env-8280'
			overflow: true
		}
		cloud:  Cloud{
			agent:  '/tmp/cloud-agent.sock'
			events: 'unix:///run/cloud-events.sock'
		}
	}

	mut defaults := new_env(map[string]string{})
	d := from_env(mut defaults).queue.connections
	assert 'cloud' !in d
	assert d['sqs'] or { QueueConnection{} } == QueueConnection{
		driver: 'sqs'
		queue:  'default'
	}
}

fn test_the_sqs_connections_read_their_overflow_store_from_the_environment() {
	mut env := new_env({
		'SQS_OVERFLOW_ENABLED':                'true'
		'SQS_OVERFLOW_STORE':                  'redis'
		'CLOUD_QUEUE_OVERFLOW_ENABLED':        'true'
		'CLOUD_QUEUE_OVERFLOW_STORE':          'database'
		'LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG': '{"connection":{"region":"us-east-2","queue":"default"}}'
	})
	queues := from_env(mut env).queue.connections
	sqs := (queues['sqs'] or { QueueConnection{} }).sqs
	assert sqs.overflow && sqs.overflow_store == 'redis'
	cloud := (queues['cloud'] or { QueueConnection{} }).sqs
	assert cloud.overflow && cloud.overflow_store == 'database'

	mut described := new_env({
		'LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG': '{"connection":{"overflow":{"enabled":true,"store":"redis"}}}'
	})
	from_cloud := (from_env(mut described).queue.connections['cloud'] or { QueueConnection{} }).sqs
	assert from_cloud.overflow && from_cloud.overflow_store == 'redis'
}

fn test_laravel_clouds_queue_description_holds_its_keys_and_agent() {
	c := cloud_from_json('{"connection":{"key":"AKID","secret":"s","token":"t"},"agent":{"enabled":true,"socket":"/run/agent.sock"}}')!
	assert c.sqs.credentials == AWSCredentials{
		access_key_id:     'AKID'
		secret_access_key: 's'
		session_token:     't'
	}
	assert c.sqs.region == 'us-east-1' && c.queue == 'default' && c.cloud.agent == '/run/agent.sock'
	mut env := new_env({
		'LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG': '[1]'
	})
	queues := from_env(mut env).queue.connections
	assert 'cloud' !in queues
	assert env.problems() == ["config: LARAVEL_CLOUD_MANAGED_QUEUES_CONFIG isn't Laravel Cloud's JSON description of managed queues"]
}

fn test_broadcasting_from_the_environment() {
	mut env := new_env({})
	defaults := from_env(mut env).broadcasting
	assert defaults.connection == 'discard'
	assert defaults.connections['reverb'] or { BroadcastConnection{} } == BroadcastConnection{
		driver: 'reverb'
		url:    'http://localhost:8080'
	}
	assert from_env(mut env).reverb == Reverb{}

	env = new_env({
		'BROADCAST_CONNECTION':       'Reverb'
		'BROADCAST_QUEUE_CONNECTION': 'database'
		'BROADCAST_QUEUE':            'broadcasts'
		'REVERB_APP_ID':              'orders'
		'REVERB_APP_KEY':             'orders-key'
		'REVERB_APP_SECRET':          'orders-secret'
		'REVERB_HOST':                '::1'
		'REVERB_PORT':                '6001'
		'REVERB_SCHEME':              'HTTPS'
	})
	cfg := from_env(mut env)
	assert env.problems() == []
	assert cfg.broadcasting == Broadcasting{
		connection:       'reverb'
		connections:      {
			'reverb':  BroadcastConnection{
				driver: 'reverb'
				app_id: 'orders'
				key:    'orders-key'
				secret: 'orders-secret'
				url:    'https://[::1]:6001'
			}
			'log':     BroadcastConnection{
				driver: 'log'
			}
			'discard': BroadcastConnection{
				driver: 'discard'
			}
		}
		queue_connection: 'database'
		queue:            'broadcasts'
	}
	assert cfg.reverb == Reverb{
		apps: [new_reverb_app('orders', 'orders-key', 'orders-secret')]
	}

	env = new_env({
		'REVERB_SCHEME': 'ws'
	})
	assert from_env(mut env).broadcasting.connections['reverb'] or { BroadcastConnection{} }.url == 'http://localhost:8080'
	assert env.problems() == ['config: REVERB_SCHEME is set to "ws", which isn\'t http or https']
}

fn test_reverb_reads_the_server_and_one_application() {
	mut env := new_env({
		'APP_BASE_PATH':                        '/srv/chat'
		'REVERB_SERVER_HOST':                   '127.0.0.1'
		'REVERB_SERVER_PORT':                   '9090'
		'REVERB_SERVER_PATH':                   '/ws'
		'REVERB_SERVER_TLS_CERT':               'certs/localhost.pem'
		'REVERB_APP_ID':                        'app-1'
		'REVERB_APP_KEY':                       'key'
		'REVERB_APP_SECRET':                    'secret'
		'REVERB_APP_ALLOWED_ORIGINS':           'localhost, *.test'
		'REVERB_APP_PING_INTERVAL':             '15'
		'REVERB_APP_MAX_CONNECTIONS':           '100'
		'REVERB_APP_ACCEPT_CLIENT_EVENTS_FROM': 'all'
		'REVERB_APP_RATE_LIMITING_ENABLED':     'true'
		'REVERB_APP_RATE_LIMIT_MAX_ATTEMPTS':   '5'
	})
	mut app := new_reverb_app('app-1', 'key', 'secret')
	app.allowed_origins = ['localhost', '*.test']
	app.ping_interval = 15 * time.second
	app.max_connections = 100
	app.client_events = .from_all
	app.rate_limit = ReverbRateLimit{
		max_attempts: 5
		decay:        time.minute
	}
	assert from_env(mut env).reverb == Reverb{
		host:            '127.0.0.1'
		port:            9090
		path:            '/ws'
		tls_certificate: 'certs/localhost.pem'
		apps:            [app]
	}
	assert env.problems() == []

	// Without an ID there's no application, and an invalid setting keeps
	// its default...
	env = new_env({
		'REVERB_APP_KEY': 'key'
	})
	assert from_env(mut env).reverb.apps == []
	env = new_env({
		'REVERB_APP_ID':                        'app'
		'REVERB_APP_ACCEPT_CLIENT_EVENTS_FROM': 'everyone'
		'REVERB_APP_PING_INTERVAL':             '0'
	})
	invalid := from_env(mut env).reverb.apps[0]
	assert invalid.client_events == .from_members
	assert invalid.ping_interval == time.minute
	problems := env.problems().join('\n')
	assert problems.contains('REVERB_APP_ACCEPT_CLIENT_EVENTS_FROM is set to "everyone", which isn\'t all, members, or none')
	assert problems.contains('REVERB_APP_PING_INTERVAL is set to "0", which isn\'t a whole number of seconds from 1 up')
}

fn test_search_from_the_environment() {
	mut env := new_env({})
	assert from_env(mut env).search == Search{}
	assert from_env(mut env).search == Search{
		engine:       'database'
		debounce_for: 5 * time.second
		max_wait:     time.minute
		meilisearch:  Meilisearch{
			host: 'http://localhost:7700'
		}
		typesense:    Typesense{
			host:     'localhost'
			port:     8108
			protocol: 'http'
		}
		turbopuffer:  Turbopuffer{
			region: 'gcp-us-central1'
		}
	}

	env = new_env({
		'SEARCH_ENGINE':               'Meilisearch'
		'SEARCH_PREFIX':               'orders_'
		'SEARCH_QUEUE':                'true'
		'MEILISEARCH_HOST':            'https://search.orders.test'
		'MEILISEARCH_KEY':             'meili-key'
		'MEILISEARCH_EMBEDDER':        'default'
		'TYPESENSE_EMBEDDING_MODEL':   'ts/all-MiniLM-L12-v2'
		'TURBOPUFFER_EMBEDDING_MODEL': 'nvidia/nemotron-3-embed-8b'
		'TYPESENSE_HOST':              'typesense.orders.test'
		'TYPESENSE_PORT':              '443'
		'TYPESENSE_PROTOCOL':          'https'
		'TYPESENSE_API_KEY':           'typesense-key'
		'TURBOPUFFER_API_KEY':         'tpuf-key'
		'TURBOPUFFER_REGION':          'aws-eu-central-1'
	})
	cfg := from_env(mut env)
	assert env.problems() == []
	assert cfg.search == Search{
		engine:       'meilisearch'
		prefix:       'orders_'
		queue:        true
		debounce_for: 5 * time.second
		max_wait:     time.minute
		meilisearch:  Meilisearch{
			host:     'https://search.orders.test'
			key:      'meili-key'
			embedder: NamedEmbedder{
				name: 'default'
			}
		}
		typesense:    Typesense{
			host:            'typesense.orders.test'
			port:            443
			protocol:        'https'
			api_key:         'typesense-key'
			embedding_model: 'ts/all-MiniLM-L12-v2'
		}
		turbopuffer:  Turbopuffer{
			api_key:         'tpuf-key'
			region:          'aws-eu-central-1'
			embedding_model: 'nvidia/nemotron-3-embed-8b'
		}
	}
}

struct MeilisearchEmbedderCase {
	vars    map[string]string
	want    MeilisearchEmbedder
	problem string
}

fn test_meilisearch_embedders_come_from_one_kind_of_variable() {
	cases := [
		MeilisearchEmbedderCase{
			vars: {}
			want: NoMeilisearchEmbedder{}
		},
		MeilisearchEmbedderCase{
			vars: {
				'MEILISEARCH_EMBEDDER': 'posts'
			}
			want: NamedEmbedder{
				name: 'posts'
			}
		},
		MeilisearchEmbedderCase{
			vars: {
				'MEILISEARCH_EMBEDDING_SOURCE':  'huggingFace'
				'MEILISEARCH_EMBEDDING_MODEL':   'BAAI/bge-small-en-v1.5'
				'MEILISEARCH_EMBEDDING_API_KEY': 'ignored'
			}
			want: HuggingFaceEmbedder{
				model: 'BAAI/bge-small-en-v1.5'
			}
		},
		MeilisearchEmbedderCase{
			vars: {
				'MEILISEARCH_EMBEDDING_SOURCE':  'openAi'
				'MEILISEARCH_EMBEDDING_MODEL':   'text-embedding-3-small'
				'MEILISEARCH_EMBEDDING_API_KEY': 'sk-test'
			}
			want: OpenAIEmbedder{
				model:   'text-embedding-3-small'
				api_key: 'sk-test'
			}
		},
		MeilisearchEmbedderCase{
			vars:    {
				'MEILISEARCH_EMBEDDING_SOURCE': 'ollama'
			}
			want:    NoMeilisearchEmbedder{}
			problem: 'config: MEILISEARCH_EMBEDDING_SOURCE is set to "ollama", which isn\'t an embedding source: use huggingFace or openAi'
		},
		MeilisearchEmbedderCase{
			vars:    {
				'MEILISEARCH_EMBEDDING_SOURCE': 'huggingFace'
			}
			want:    NoMeilisearchEmbedder{}
			problem: 'config: MEILISEARCH_EMBEDDING_SOURCE is set to "huggingFace", but MEILISEARCH_EMBEDDING_MODEL isn\'t set: name the model to embed with, such as BAAI/bge-small-en-v1.5'
		},
		MeilisearchEmbedderCase{
			vars:    {
				'MEILISEARCH_EMBEDDING_SOURCE': 'openAi'
				'MEILISEARCH_EMBEDDING_MODEL':  'text-embedding-3-small'
			}
			want:    NoMeilisearchEmbedder{}
			problem: 'config: MEILISEARCH_EMBEDDING_SOURCE is set to "openAi", but MEILISEARCH_EMBEDDING_API_KEY isn\'t set: set it to the OpenAI API key that Meilisearch embeds with'
		},
		MeilisearchEmbedderCase{
			vars:    {
				'MEILISEARCH_EMBEDDER':         'posts'
				'MEILISEARCH_EMBEDDING_SOURCE': 'openAi'
			}
			want:    NoMeilisearchEmbedder{}
			problem: "config: MEILISEARCH_EMBEDDER and MEILISEARCH_EMBEDDING_SOURCE are both set, but Meilisearch embeds with one embedder: set MEILISEARCH_EMBEDDER to use an embedder you set up in each index's settings, or MEILISEARCH_EMBEDDING_SOURCE to have search:index set one up"
		},
	]
	for c in cases {
		mut env := new_env(c.vars)
		got := from_env(mut env).search.meilisearch.embedder
		assert got == c.want, '${c.vars} read ${got}'
		want_problems := if c.problem == '' { []string{} } else { [c.problem] }
		assert env.problems() == want_problems, '${c.vars}'
	}
}

fn test_workflow_from_the_environment() {
	mut env := new_env({})
	assert from_env(mut env).workflow == Workflow{}

	env = new_env({
		'WORKFLOW_STORE':         'Database'
		'DB_WORKFLOW_CONNECTION': 'workflows'
	})
	assert from_env(mut env).workflow == Workflow{
		store:      'database'
		connection: 'workflows'
	}
}

fn test_social_from_the_environment() {
	mut env := new_env({})
	assert from_env(mut env).social == Social{}

	env = new_env({
		'GITHUB_CLIENT_ID':     'Iv1.8a61f9b3a7aba766'
		'GITHUB_CLIENT_SECRET': 'github-secret'
		'GITHUB_REDIRECT_URI':  '/login/github/callback'
		'GITHUB_URL':           'https://github.example.com/'
		'GOOGLE_CLIENT_ID':     'google-only-id'
		'MICROSOFT_TENANT':     'organizations'
	})
	assert from_env(mut env).social == Social{
		github:           OAuthClient{
			client_id:     'Iv1.8a61f9b3a7aba766'
			client_secret: 'github-secret'
			redirect_uri:  '/login/github/callback'
		}
		github_url:       'https://github.example.com'
		microsoft_tenant: 'organizations'
	}
}

// The server parts of the Go port's TestDefault and TestFromEnv.
fn test_server_configuration_from_the_environment() {
	mut defaults := new_env(map[string]string{})
	d := from_env(mut defaults).server
	assert d.host == '127.0.0.1' && d.port == 8000 && d.shutdown_timeout == 20
	assert d.max_file_uploads == 20 && d.max_input_vars == 1000 && d.max_connections == 8192
	mut env := new_env({
		'SERVER_HOST':             '0.0.0.0'
		'SERVER_PORT':             '9000'
		'SERVER_SHUTDOWN_TIMEOUT': '5'
		'SERVER_MAX_FILE_UPLOADS': '3'
		'SERVER_MAX_INPUT_VARS':   '50'
		'SERVER_MAX_CONNECTIONS':  '2048'
	})
	s := from_env(mut env).server
	assert env.problems() == []
	assert s.host == '0.0.0.0' && s.port == 9000 && s.shutdown_timeout == 5
	assert s.max_file_uploads == 3 && s.max_input_vars == 50 && s.max_connections == 2048
}
