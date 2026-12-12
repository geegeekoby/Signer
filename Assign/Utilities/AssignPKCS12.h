//
//  AssignPKCS12.h
//  Assign
//
//  Part of Assign (GPL-3.0-or-later).
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// Returns a password-protected PKCS#12 holding the private key and its matching certificate from the profile, or nil.
NSData * _Nullable AssignCreatePKCS12(NSData *privateKeyFile, NSData *provision, NSString *password, NSString *friendlyName, NSError * _Nullable * _Nullable error);
NS_ASSUME_NONNULL_END
