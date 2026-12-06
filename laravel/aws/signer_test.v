module aws

import time
import laravel.httpclient

// The get-vanilla case of AWS's Signature Version 4 test suite.
fn test_sign_matches_the_aws_test_suite() {
	s := Signer{
		credentials: Provider(&Static{})
		region:      'us-east-1'
		service:     'service'
	}
	mut req := &httpclient.Request{
		method: 'GET'
		url:    'https://example.amazonaws.com/'
		header: httpclient.Header(map[string][]string{})
	}

	s.sign_at(Credentials{
		access_key_id:     'AKIDEXAMPLE'
		secret_access_key: 'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY'
	}, mut req, payload_hash([]u8{}), time.new(year: 2015, month: 8, day: 30, hour: 12, minute: 36))

	assert req.header.get('Authorization') == 'AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31'
}

// The example in AWS's guide to presigned URLs, "Authenticating Requests:
// Using Query Parameters".
fn test_presign_matches_the_aws_example() {
	s := Signer{
		credentials: Provider(&Static{})
		region:      'us-east-1'
		service:     's3'
	}

	got := s.presign_at(Credentials{
		access_key_id:     'AKIAIOSFODNN7EXAMPLE'
		secret_access_key: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY'
	}, 'GET', 'https://examplebucket.s3.amazonaws.com/test.txt', 24 * time.hour, time.new(
		year:  2013
		month: 5
		day:   24
	))

	assert got == 'https://examplebucket.s3.amazonaws.com/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404'
}
