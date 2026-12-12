//
//  AssignPKCS12.m
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Builds a real PKCS#12 from a stored PEM private key and the Apple-issued certificate
//  inside a provisioning profile, using the OpenSSL that zsign already links.
//

#import "AssignPKCS12.h"
#import <openssl/pem.h>
#import <openssl/pkcs12.h>
#import <openssl/pkcs7.h>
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
	NSString *failure = nil;
	EVP_PKEY *pkey = NULL;
	X509 *cert = NULL;
	PKCS12 *p12 = NULL;
	BIO *bio = NULL;
	NSArray *certs = nil;

	// The stored key is a PEM private key for Apple ID signing.
	BIO *keyBIO = BIO_new_mem_buf(privateKeyFile.bytes, (int)privateKeyFile.length);
	if (keyBIO) {
		pkey = PEM_read_bio_PrivateKey(keyBIO, NULL, NULL, NULL);
		BIO_free(keyBIO);
	}

	NSData *payload = AssignProfilePayload(provision);
	if (!payload) {
		failure = @"The provisioning profile couldn't be read.";
	} else {
		NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:payload options:NSPropertyListImmutable format:NULL error:NULL];
		certs = [plist isKindOfClass:[NSDictionary class]] ? plist[@"DeveloperCertificates"] : nil;
		if (![certs isKindOfClass:[NSArray class]] || certs.count == 0) failure = @"The provisioning profile has no developer certificate.";
	}

	if (!failure && !pkey) failure = @"Assign couldn't read this certificate's private key.";

	if (!failure) {
		for (id item in certs) {
			if (![item isKindOfClass:[NSData class]]) continue;
			NSData *der = item;
			const unsigned char *cp = der.bytes;
			X509 *candidate = d2i_X509(NULL, &cp, (long)der.length);
			if (!candidate) continue;
			if (AssignSameKey(X509_get0_pubkey(candidate), pkey)) { cert = candidate; break; }
			X509_free(candidate);
		}
		if (!cert) failure = @"None of the certificates in the profile matches Assign's private key.";
	}

	if (!failure) {
		// Legacy-compatible encryption (PBE-SHA1-3DES) so iOS and other signers accept the file.
		p12 = PKCS12_create(password.UTF8String, friendlyName.UTF8String, pkey, cert, NULL,
							NID_pbe_WithSHA1And3_Key_TripleDES_CBC, NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
							2048, -1, 0);
		if (!p12) failure = @"OpenSSL couldn't create the .p12 file.";
		// PKCS12_create with mac_iter -1 writes no MAC, and Assign's import check (PKCS12_verify_mac) then
		// rejects the file whatever the password. Add a standard SHA-1 MAC with 2048 iterations.
		if (p12 && PKCS12_set_mac(p12, password.UTF8String, -1, NULL, 0, 2048, EVP_sha1()) != 1) {
			PKCS12_free(p12);
			p12 = NULL;
			failure = @"OpenSSL couldn't add the password check to the .p12 file.";
		}
	}

	if (!failure) {
		bio = BIO_new(BIO_s_mem());
		if (!bio || i2d_PKCS12_bio(bio, p12) != 1) {
			failure = @"OpenSSL couldn't write the .p12 file.";
		} else {
			char *data = NULL;
			long len = BIO_get_mem_data(bio, &data);
			result = [NSData dataWithBytes:data length:(NSUInteger)len];
		}
	}

	if (bio) BIO_free(bio);
	if (p12) PKCS12_free(p12);
	if (cert) X509_free(cert);
	if (pkey) EVP_PKEY_free(pkey);
	ERR_clear_error();
	if (failure) {
		if (error) *error = AssignPKCS12Error(failure);
		return nil;
	}
	return result;
}
