module aws

import context
import encoding.xml
import time
import laravel.httpclient

// sts_endpoint returns STS's URL for a region and the region its requests
// are signed for. AWS_ENDPOINT_URL_STS or AWS_ENDPOINT_URL replace it, such
// as for a local emulator.
fn (e Environment) sts_endpoint(region string) (string, string) {
	mut override := e.getenv('AWS_ENDPOINT_URL_STS')
	if override == '' {
		override = e.getenv('AWS_ENDPOINT_URL')
	}
	if override != '' {
		return override.trim_right('/') + '/', if region != '' { region } else { 'us-east-1' }
	}
	if region == '' {
		return 'https://sts.amazonaws.com/', 'us-east-1'
	}
	if region.starts_with('cn-') {
		return 'https://sts.${region}.amazonaws.com.cn/', region
	}
	return 'https://sts.${region}.amazonaws.com/', region
}

// session_name is the role session name to use when none is configured.
fn (e Environment) session_name(configured string) string {
	return if configured != '' { configured } else { 'laravel-${e.now().unix()}' }
}

// assume_role asks STS for a role's credentials, signing the request with
// the credentials of source.
fn (e Environment) assume_role(ctx context.Context, source Provider, region string, role string, session string, external_id string, duration time.Duration) !Credentials {
	mut form := httpclient.Values(map[string][]string{})
	form['Action'] = ['AssumeRole']
	form['RoleArn'] = [role]
	form['RoleSessionName'] = [e.session_name(session)]
	form['DurationSeconds'] = [(i64(duration) / i64(time.second)).str()]
	if external_id != '' {
		form['ExternalId'] = [external_id]
	}
	return e.call_sts(ctx, region, form, source)
}

// assume_role_with_web_identity trades the token in token_file for a
// role's credentials. The token is read on each call, since it rotates.
fn (e Environment) assume_role_with_web_identity(ctx context.Context, region string, role string, session string, token_file string) !Credentials {
	token := os_read(token_file) or {
		return error('aws: reading the web identity token: ${err.msg()}')
	}
	mut form := httpclient.Values(map[string][]string{})
	form['Action'] = ['AssumeRoleWithWebIdentity']
	form['RoleArn'] = [role]
	form['RoleSessionName'] = [e.session_name(session)]
	form['WebIdentityToken'] = [token.trim_space()]
	return e.call_sts(ctx, region, form, none)
}

// call_sts sends an STS action, signed with source's credentials when
// there is a source, and returns the credentials STS answers with.
fn (e Environment) call_sts(ctx context.Context, region string, form_in httpclient.Values, source ?Provider) !Credentials {
	mut form := httpclient.Values(map[string][]string(form_in).clone())
	action := form.get('Action')
	form['Version'] = ['2011-06-15']
	body := form.encode()
	endpoint, signing_region := e.sts_endpoint(region)
	mut client := e.client.body(body.bytes(), 'application/x-www-form-urlencoded; charset=utf-8')
	if provider := source {
		mut signer := &Signer{
			credentials: provider
			region:      signing_region
			service:     'sts'
		}
		hash := payload_hash(body.bytes())
		credentials := signer.credentials.retrieve(ctx) or {
			return error('aws: the credentials to call ${action} with: ${required(err).msg()}')
		}
		client = client.before_sending(fn [signer, credentials, hash] (mut req httpclient.Request) ! {
			signer.sign_at(credentials, mut req, hash, time.utc())
		})
	}
	role := form.get('RoleArn')
	answer := send(client, ctx, 'POST', endpoint) or {
		if err is HttpError {
			code, message := xml_error(err.full)
			if code != '' {
				return error('aws: STS ${action} for ${role} answered ${code}: ${message}')
			}
		}
		return error('aws: STS ${action} for ${role}: ${err.msg()}')
	}
	doc := xml.XMLDocument.from_string(answer.bytestr()) or {
		return error("aws: reading STS's answer to ${action}: ${err.msg()}")
	}
	found := doc.get_elements_by_tag('Credentials')
	if found.len == 0 {
		return error('aws: STS answered ${action} without credentials')
	}
	given := found[0]
	key_id := text_of(given, 'AccessKeyId')
	if key_id == '' {
		return error('aws: STS answered ${action} without credentials')
	}
	expiration := text_of(given, 'Expiration')
	mut expires := time.Time{}
	if expiration != '' {
		expires = parse_rfc3339(expiration) or {
			return error("aws: reading STS's answer to ${action}: ${err.msg()}")
		}
	}
	return Credentials{
		access_key_id:     key_id
		secret_access_key: text_of(given, 'SecretAccessKey')
		session_token:     text_of(given, 'SessionToken')
		expires:           expires
	}
}

// xml_error returns the code and message of an AWS error answer.
fn xml_error(body string) (string, string) {
	doc := xml.XMLDocument.from_string(body) or { return '', '' }
	errors := doc.get_elements_by_tag('Error')
	if errors.len == 0 {
		return '', ''
	}
	return text_of(errors[0], 'Code'), text_of(errors[0], 'Message')
}

// text_of returns the text of the first element called tag below node.
pub fn text_of(node xml.XMLNode, tag string) string {
	found := node.get_elements_by_tag(tag)
	if found.len == 0 {
		return ''
	}
	return node_text(found[0])
}

// node_text returns an element's text.
pub fn node_text(node xml.XMLNode) string {
	mut out := ''
	for child in node.children {
		if child is string {
			out += child
		} else if child is xml.XMLCData {
			out += child.text
		}
	}
	return out.trim_space()
}

fn os_read(path string) !string {
	return read_file(path)
}
