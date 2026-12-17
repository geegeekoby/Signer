//
//  AssignSecSign.h
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//  Signs guest Mach-O files with Apple's own on-device code signer (Security.framework),
//  the same way LiveContainer signs its guests since it dropped zsign.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// DER of the certificate inside `provision` (a .mobileprovision) whose public key matches the PEM private key, or nil.
NSData * _Nullable AssignMatchingCertificateDER(NSData *privateKeyPEM, NSData *provision);

/// Signs every file in `paths` in place with the certificate and PEM private key, no entitlements,
/// using Security.framework's SecCodeSigner. Each file is signed as a fresh copy and renamed over
/// the original, so the kernel never sees a cached signature.
/// Returns nil on success, or a description of what failed.
NSString * _Nullable AssignSecSignFiles(NSArray<NSString *> *paths, NSData *privateKeyPEM, NSData *certificateDER, NSString *identifier);

NS_ASSUME_NONNULL_END
