//
//  AssignNotify.m — Assign (GPL-3.0-or-later)
//  Injected into a guest app signed with the Cloud choice. Reads its config from
//  <app>/AssignNotify.plist, captures the Instagram sessionid from cookie storage
//  after login, and POSTs it to Assign Web. The session value is never logged.
//
#import <Foundation/Foundation.h>

__attribute__((constructor))
static void AssignNotifyInit(void) {
	@autoreleasepool {
		NSString *cfgPath = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"AssignNotify.plist"];
		NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:cfgPath];
		if (![cfg isKindOfClass:NSDictionary.class]) return;
		NSString *base = cfg[@"base"], *token = cfg[@"token"], *bundleId = cfg[@"bundleId"];
		if (base.length == 0 || token.length == 0 || bundleId.length == 0) return;

		[NSThread detachNewThreadWithBlock:^{
			NSString *last = nil;
			while (1) {
				@autoreleasepool {
					NSString *ds = nil, *sid = nil;
					for (NSHTTPCookie *c in NSHTTPCookieStorage.sharedHTTPCookieStorage.cookies) {
						if ([c.domain containsString:@"instagram.com"]) {
							if ([c.name isEqualToString:@"sessionid"]) sid = c.value;
							else if ([c.name isEqualToString:@"ds_user_id"]) ds = c.value;
						}
					}
					if (sid.length && ![sid isEqualToString:last]) {
						NSURL *u = [NSURL URLWithString:[base stringByAppendingString:@"/api/notify?op=ingest"]];
						if (u) {
							NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
							r.HTTPMethod = @"POST";
							[r setValue:@"application/json" forHTTPHeaderField:@"content-type"];
							[r setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
							NSMutableDictionary *b = [@{@"bundleId": bundleId, @"sessionid": sid} mutableCopy];
							if (ds.length) b[@"dsUserId"] = ds;
							r.HTTPBody = [NSJSONSerialization dataWithJSONObject:b options:0 error:NULL];
							[[NSURLSession.sharedSession dataTaskWithRequest:r] resume];
							last = sid;
						}
					}
				}
				[NSThread sleepForTimeInterval:20.0];
			}
		}];
	}
}
