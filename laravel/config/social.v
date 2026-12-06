module config

// Social holds the OAuth clients of the social login providers. Each
// provider's client is none until both its client ID and client secret are
// set.
pub struct Social {
pub mut:
	// google is Google's OAuth client, from GOOGLE_CLIENT_ID,
	// GOOGLE_CLIENT_SECRET and GOOGLE_REDIRECT_URI.
	google ?OAuthClient
	// github is GitHub's OAuth app, from GITHUB_CLIENT_ID,
	// GITHUB_CLIENT_SECRET and GITHUB_REDIRECT_URI.
	github ?OAuthClient
	// github_url is the address of a GitHub Enterprise Server that GitHub
	// users log in through, such as https://github.example.com, from
	// GITHUB_URL. Empty, they log in through github.com.
	github_url string
	// microsoft is Microsoft's app registration, from MICROSOFT_CLIENT_ID,
	// MICROSOFT_CLIENT_SECRET and MICROSOFT_REDIRECT_URI.
	microsoft ?OAuthClient
	// microsoft_tenant is the tenant users sign in through, from
	// MICROSOFT_TENANT: common (work, school and personal accounts),
	// organizations, consumers, or a tenant's ID.
	microsoft_tenant string = 'common'
}

// OAuthClient holds the OAuth credentials a provider's developer console
// issues.
pub struct OAuthClient {
pub mut:
	// client_id is the public OAuth client identifier.
	client_id string
	// client_secret is the private OAuth client secret.
	client_secret string
	// redirect_uri is the callback URL registered with the provider. A path
	// such as /login/google/callback resolves against app.url. Empty, it's
	// /auth/{provider}/callback.
	redirect_uri string
}

fn social_from_env(env &Env) Social {
	return Social{
		google:           oauth_client_from_env(env, 'GOOGLE')
		github:           oauth_client_from_env(env, 'GITHUB')
		github_url:       env.string('GITHUB_URL', '').trim_right('/')
		microsoft:        oauth_client_from_env(env, 'MICROSOFT')
		microsoft_tenant: env.string('MICROSOFT_TENANT', 'common')
	}
}

fn oauth_client_from_env(env &Env, prefix string) ?OAuthClient {
	id := env.lookup(prefix + '_CLIENT_ID') or { return none }
	secret := env.lookup(prefix + '_CLIENT_SECRET') or { return none }
	return OAuthClient{
		client_id:     id
		client_secret: secret
		redirect_uri:  env.string(prefix + '_REDIRECT_URI', '')
	}
}
