// reverb_tls_check_pair reports whether a PEM certificate chain's first
// certificate and a PEM private key belong together: 0 when they do, or
// mbedtls's error.
#include <string.h>
#include "mbedtls/x509_crt.h"
#include "mbedtls/pk.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/entropy.h"

static int reverb_tls_check_pair(const char *cert, const char *key) {
	mbedtls_x509_crt crt;
	mbedtls_pk_context pk;
	mbedtls_entropy_context entropy;
	mbedtls_ctr_drbg_context drbg;
	mbedtls_x509_crt_init(&crt);
	mbedtls_pk_init(&pk);
	mbedtls_entropy_init(&entropy);
	mbedtls_ctr_drbg_init(&drbg);
	int ret = mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &entropy, NULL, 0);
	if (ret == 0) {
		ret = mbedtls_x509_crt_parse(&crt, (const unsigned char *)cert, strlen(cert) + 1);
	}
	if (ret == 0) {
		ret = mbedtls_pk_parse_key(&pk, (const unsigned char *)key, strlen(key) + 1, NULL, 0,
			mbedtls_ctr_drbg_random, &drbg);
	}
	if (ret == 0) {
		ret = mbedtls_pk_check_pair(&crt.pk, &pk, mbedtls_ctr_drbg_random, &drbg);
	}
	mbedtls_x509_crt_free(&crt);
	mbedtls_pk_free(&pk);
	mbedtls_ctr_drbg_free(&drbg);
	mbedtls_entropy_free(&entropy);
	return ret;
}
