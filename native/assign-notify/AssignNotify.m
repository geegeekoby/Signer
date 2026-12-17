//
//  AssignNotify.m — Assign (GPL-3.0-or-later)
//  Injected into a guest app signed with the Cloud choice. Reads its config from
//  <app>/AssignNotify.plist.
//
//  Instagram: captures the sessionid from cookie storage after login and POSTs it
//  to Assign Web, which checks the account while the app is closed. The session
//  value is never logged.
//
//  Any other app: forwards notifications the app posts through iOS (UNUserNotificationCenter)
//  to Assign Web, which pushes them through ntfy. Assign Web has no account checker for
//  those apps, so nothing is sent until the app posts a notification.
//
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>

static NSString *gBase;
static NSString *gToken;
static NSString *gBundleId;
static NSMutableSet<NSString *> *gSent;
static NSObject *gSentLock;

static BOOL ANIsInstagram(NSString *bundleId) {
	NSString *b = bundleId.lowercaseString;
	return [b isEqualToString:@"com.burbn.instagram"] || [b hasPrefix:@"com.burbn.instagram."];
}

static void ANPost(NSDictionary *body) {
	if (gBase.length == 0 || gToken.length == 0 || body == nil) return;
	NSURL *u = [NSURL URLWithString:[gBase stringByAppendingString:@"/api/notify?op=ingest"]];
	if (!u) return;
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
	r.HTTPMethod = @"POST";
	[r setValue:@"application/json" forHTTPHeaderField:@"content-type"];
	[r setValue:[@"Bearer " stringByAppendingString:gToken] forHTTPHeaderField:@"Authorization"];
	r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
	if (r.HTTPBody) [[NSURLSession.sharedSession dataTaskWithRequest:r] resume];
}

static NSString *ANCallStr(id obj, SEL sel) {
	if (!obj || ![obj respondsToSelector:sel]) return nil;
	id v = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
	return [v isKindOfClass:NSString.class] ? v : nil;
}

static void ANForwardNotification(NSString *ident, NSString *title, NSString *body) {
	title = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	body = [body stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	if (title.length == 0 && body.length == 0) return;
	NSString *key = [NSString stringWithFormat:@"%@\n%@\n%@", ident ?: @"", title ?: @"", body ?: @""];
	@synchronized (gSentLock) {
		if ([gSent containsObject:key]) return;
		if (gSent.count > 200) [gSent removeAllObjects];
		[gSent addObject:key];
	}
	NSMutableDictionary *event = [NSMutableDictionary dictionary];
	if (ident.length) event[@"id"] = ident;
	if (title.length) event[@"title"] = title;
	if (body.length) event[@"body"] = body;
	ANPost(@{@"bundleId": gBundleId, @"events": @[event]});
}

typedef void (*ANAddReqIMP)(id, SEL, id, id);
static ANAddReqIMP gAddReq;

static void ANAddReq(id self, SEL _cmd, id request, id completion) {
	@autoreleasepool {
		NSString *ident = ANCallStr(request, @selector(identifier));
		id content = (request && [request respondsToSelector:@selector(content)]) ? ((id (*)(id, SEL))objc_msgSend)(request, @selector(content)) : nil;
		ANForwardNotification(ident, ANCallStr(content, @selector(title)), ANCallStr(content, @selector(body)));
	}
	if (gAddReq) gAddReq(self, _cmd, request, completion);
}

static void ANInstallRelay(void) {
	dlopen("/System/Library/Frameworks/UserNotifications.framework/UserNotifications", RTLD_LAZY);
	Class cls = NSClassFromString(@"UNUserNotificationCenter");
	Method m = class_getInstanceMethod(cls, @selector(addNotificationRequest:withCompletionHandler:));
	if (!m) return;
	gAddReq = (ANAddReqIMP)method_getImplementation(m);
	method_setImplementation(m, (IMP)ANAddReq);
}

static void ANWatchInstagram(void) {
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
					NSMutableDictionary *b = [@{@"bundleId": gBundleId, @"sessionid": sid} mutableCopy];
					if (ds.length) b[@"dsUserId"] = ds;
					ANPost(b);
					last = sid;
				}
			}
			[NSThread sleepForTimeInterval:20.0];
		}
	}];
}

__attribute__((constructor))
static void AssignNotifyInit(void) {
	@autoreleasepool {
		NSString *cfgPath = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"AssignNotify.plist"];
		NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:cfgPath];
		if (![cfg isKindOfClass:NSDictionary.class]) return;
		NSString *base = cfg[@"base"], *token = cfg[@"token"], *bundleId = cfg[@"bundleId"];
		if (base.length == 0 || token.length == 0 || bundleId.length == 0) return;
		gBase = base;
		gToken = token;
		gBundleId = bundleId;
		gSent = [NSMutableSet set];
		gSentLock = [NSObject new];
		if (ANIsInstagram(bundleId)) ANWatchInstagram();
		else ANInstallRelay();
	}
}
