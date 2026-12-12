//
//  AssignPKCS12.m
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Builds a real PKCS#12 from a stored PEM private key and the Apple-issued certificate
//  inside a provisioning profile, using the OpenSSL that zsign already links.
//  OpenSSL's symbols are resolved at link time from Zsign's OpenSSL dependency.
//

#import "AssignPKCS12.h"
#import <openssl/pem.h>
#import <openssl/pkcs12.h>
#import <openssl/x509.h>
#import <openssl/evp.h>
#import <openssl/err.h>

static NSError *AssignPKCS12Error(NSString *message) {
	return [NSError errorWithDomain:@"AssignPKCS12" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

static BOOL AssignSameKey(EVP_PKEY *a, EVP_PKEY *b) {
	if (!a || !b) return NO;
#if OPENSSL_VERSION_NUMBER >= 0x30000000L
	return EVP_PKEY_eq(a, b) == 1;
#else
	return EVP_PKEY_cmp(a, b) == 1;
#endif
}

/// Reads the DER-encoded profile inside the CMS container of a .mobileprovision.
static NSData *AssignProfilePayload(NSData *profile) {
	const unsigned char *p = profile.bytes;
	PKCS7 *p7 = d2i_PKCS7(NULL, &p, (long)profile.length);
	if (!p7) return nil;
	NSData *out = nil;
	if (PKCS7_type_is_signed(p7) && p7->d.sign && p7->d.sign->contents) {
		ASN1_OCTET_STRING *content = p7->d.sign->contents->d.data;
		if (content && content->data) out = [NSData dataWithBytes:content->data length:(NSUInteger)content->length];
	}
	PKCS7_free(p7);
	return out;
}

NSData *AssignCreatePKCS12(NSData *privateKeyFile, NSData *provision, NSString *password, NSString *friendlyName, NSError **error) {
	NSData *result = nil;
	EVP_PKEY *pkey = NULL;
	X509 *cert = NULL;
	PKCS12 *p12 = NULL;
	BIO *bio = NULL;

	// The stored key is either a PEM private key (Apple ID signing) or a PKCS#12 (imported certificate).
	BIO *keyBIO = BIO_new_mem_buf(privateKeyFile.bytes, (int)privateKeyFile.length);
	if (keyBIO) {
		pkey = PEM_read_bio_PrivateKey(keyBIO, NULL, NULL, NULL);
		BIO_free(keyBIO);
	}

	NSData *payload = AssignProfilePayload(provision);
	if (!payload) {
		if (error) *error = AssignPKCS12Error(@"The provisioning profile couldn't be read.");
		goto done;
	}
	NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:payload options:NSPropertyListImmutable format:NULL error:NULL];
	NSArray *certs = [plist isKindOfClass:[NSDictionary class]] ? plist[@"DeveloperCertificates"] : nil;
	if (![certs isKindOfClass:[NSArray class]] || certs.count == 0) {
		if (error) *error = AssignPKCS12Error(@"The provisioning profile has no developer certificate.");
		goto done;
	}

	if (!pkey) {
		// Imported .p12: unlock it with the saved password (empty when there isn't one) and take its key.
		BIO *storedBIO = BIO_new_mem_buf(privateKeyFile.bytes, (int)privateKeyFile.length);
			PKCS12 *stored = storedBIO ? d2i_PKCS12_bio(storedBIO, NULL) : NULL;
			if (storedBIO) BIO_free(storedBIO);
		if (stored) {
			PKCS12_parse(stored, "", &pkey, NULL, NULL);
			PKCS12_free(stored);
		}
	}
	if (!pkey) {
		if (error) *error = AssignPKCS12Error(@"Assign couldn't read this certificate's private key.");
		goto done;
	}

	for (id item in certs) {
		if (![item isKindOfClass:[NSData class]]) continue;
		NSData *der = item;
		const unsigned char *cp = der.bytes;
		X509 *candidate = d2i_X509(NULL, &cp, (long)der.length);
		if (!candidate) continue;
		if (AssignSameKey(X509_get0_pubkey(candidate), pkey)) { cert = candidate; break; }
		X509_free(candidate);
	}
	if (!cert) {
		if (error) *error = AssignPKCS12Error(@"None of the certificates in the profile matches Assign's private key.");
		goto done;
	}

	// Legacy-compatible encryption (PBE-SHA1-3DES) so iOS and other signers accept the file.
	p12 = PKCS12_create(password.UTF8String, friendlyName.UTF8String, pkey, cert, NULL,
						NID_pbe_WithSHA1And3_Key_TripleDES_CBC, NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
						2048, -1, 0);
	if (!p12) {
		if (error) *error = AssignPKCS12Error(@"OpenSSL couldn't create the .p12 file.");
		goto done;
	}
	bio = BIO_new(BIO_s_mem());
	if (!bio || i2d_PKCS12_bio(bio, p12) != 1) {
		if (error) *error = AssignPKCS12Error(@"OpenSSL couldn't write the .p12 file.");
		goto done;
	}
	{
		char *data = NULL;
		long len = BIO_get_mem_data(bio, &data);
		result = [NSData dataWithBytes:data length:(NSUInteger)len];
	}
done:
	if (bio) BIO_free(bio);
	if (p12) PKCS12_free(p12);
	if (cert) X509_free(cert);
	if (pkey) EVP_PKEY_free(pkey);
	ERR_clear_error();
	return result;
}
