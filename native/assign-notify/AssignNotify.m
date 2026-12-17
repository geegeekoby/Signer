//
//  AssignNotify.m — Assign (GPL-3.0-or-later)
//
//  Injected into a guest app signed with Cloud. Reads <app>/AssignNotify.plist.
//
//  Instagram keeps the sessionid cookie capture. Assign Web's Instagram checker is unchanged.
//
//  Any other app: hooks NSURLSession (and URLSession web socket / stream tasks) to learn one
//  authenticated read request — a "check recipe" — and uploads it to Assign Web over the
//  paired device channel. Assign Web replays that request about once a minute while this
//  process is gone, including after a swipe-kill.
//
//  Passwords are never uploaded or logged. Login and write requests are skipped.
//  Apps that only keep a websocket, MQTT, or other long-lived socket open, with no HTTP
//  poll (Messenger, WhatsApp, Discord style), are reported as socket-only. TLS bytes on a
//  raw socket are not readable from here, so those apps cannot be checked while closed.
//
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/log.h>

static NSString *gBase;
static NSString *gBaseHost;
static NSString *gToken;
static NSString *gBundleId;
static NSString *gName;
static NSObject *gLock;
static NSMutableDictionary<NSString *, NSNumber *> *gRepeats;
static NSString *gLastSig;
static NSTimeInterval gLastUpload;
static BOOL gSawSocket;
static BOOL gUploadedHTTP;
static BOOL gUploadedSocket;
static os_log_t gLog;

typedef struct { Class cls; IMP imp; } ANOrig;
static ANOrig gDataReq[8], gDataComp[8], gDataURL[8], gDataURLComp[8];
static ANOrig gUpData[8], gUpComp[8], gResume[8], gSession3[8];
static ANOrig gWsURL[8], gWsURLP[8], gWsReq[8], gStream[8];
static int gDataReqN, gDataCompN, gDataURLN, gDataURLCompN;
static int gUpDataN, gUpCompN, gResumeN, gSession3N;
static int gWsURLN, gWsURLPN, gWsReqN, gStreamN;

static void ANNoteSocket(void);
static void ANScore(NSString *url, NSString *method, NSDictionary *headers, NSString *body, NSURLResponse *response, NSError *error);

static os_log_t ANLog(void) {
	if (!gLog) gLog = os_log_create("com.geegeekoby.assign.notify", "notify");
	return gLog;
}

static BOOL ANIsInstagram(NSString *bundleId) {
	NSString *b = bundleId.lowercaseString;
	return [b isEqualToString:@"com.burbn.instagram"] || [b hasPrefix:@"com.burbn.instagram."];
}

static void ANPost(NSString *op, NSDictionary *body) {
	if (gBase.length == 0 || gToken.length == 0 || body == nil) return;
	NSURL *u = [NSURL URLWithString:[gBase stringByAppendingFormat:@"/api/notify?op=%@", op]];
	if (!u) return;
	NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
	r.HTTPMethod = @"POST";
	[r setValue:@"application/json" forHTTPHeaderField:@"content-type"];
	[r setValue:[@"Bearer " stringByAppendingString:gToken] forHTTPHeaderField:@"Authorization"];
	r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
	if (r.HTTPBody) [[NSURLSession.sharedSession dataTaskWithRequest:r] resume];
}

static void ANRegister(void) {
	NSString *name = gName;
	if (name.length == 0) {
		id display = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"];
		id shortName = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"];
		if ([display isKindOfClass:NSString.class] && [(NSString *)display length]) name = display;
		else if ([shortName isKindOfClass:NSString.class]) name = shortName;
	}
	NSMutableDictionary *b = [@{@"bundleId": gBundleId, @"method": @"cloud"} mutableCopy];
	if (name.length) b[@"name"] = name;
	ANPost(@"register", b);
}

#pragma mark - Method replacement

static IMP ANLookup(id self, ANOrig *table, int n) {
	for (Class c = object_getClass(self); c; c = class_getSuperclass(c)) {
		for (int i = 0; i < n; i++) if (table[i].cls == c) return table[i].imp;
	}
	return NULL;
}

static void ANInstall(Class cls, SEL sel, IMP imp, ANOrig *table, int *n) {
	for (Class c = cls; c && *n < 8; c = class_getSuperclass(c)) {
		unsigned int count = 0;
		Method *methods = class_copyMethodList(c, &count);
		for (unsigned int i = 0; methods && i < count; i++) {
			if (method_getName(methods[i]) != sel) continue;
			IMP cur = method_getImplementation(methods[i]);
			if (cur == imp) break;
			table[*n].cls = c;
			table[*n].imp = cur;
			(*n)++;
			method_setImplementation(methods[i], imp);
			break;
		}
		free(methods);
	}
}

static void ANInstallSession(SEL sel, IMP imp, ANOrig *table, int *n) {
	Class roots[] = {
		NSClassFromString(@"__NSCFURLSession"),
		NSClassFromString(@"__NSCFURLLocalSession"),
		NSClassFromString(@"__NSURLSessionLocal"),
		NSURLSession.class,
	};
	for (int i = 0; i < 4; i++) if (roots[i]) ANInstall(roots[i], sel, imp, table, n);
}

static void ANInstallTask(SEL sel, IMP imp, ANOrig *table, int *n) {
	Class roots[] = {
		NSClassFromString(@"__NSCFURLSessionTask"),
		NSClassFromString(@"__NSCFLocalSessionTask"),
		NSURLSessionTask.class,
	};
	for (int i = 0; i < 3; i++) if (roots[i]) ANInstall(roots[i], sel, imp, table, n);
}

#pragma mark - Recipe selection

static NSDictionary *ANHeaders(NSURLRequest *request) {
	NSDictionary *all = request.allHTTPHeaderFields;
	if (![all isKindOfClass:NSDictionary.class]) return @{};
	NSMutableDictionary *out = [NSMutableDictionary dictionary];
	for (NSString *key in all) {
		if (out.count >= 40) break;
		NSString *lk = key.lowercaseString;
		if ([lk containsString:@"password"] || [lk containsString:@"passwd"] || [lk containsString:@"secret"]) continue;
		BOOL keep = [lk isEqualToString:@"authorization"] || [lk isEqualToString:@"cookie"] || [lk isEqualToString:@"accept"]
			|| [lk isEqualToString:@"accept-language"] || [lk isEqualToString:@"content-type"] || [lk isEqualToString:@"user-agent"]
			|| [lk isEqualToString:@"referer"] || [lk isEqualToString:@"origin"] || [lk hasPrefix:@"x-"];
		if (!keep) continue;
		NSString *val = all[key];
		if (![val isKindOfClass:NSString.class] || val.length == 0 || val.length > 4096) continue;
		if ([val rangeOfString:@"password=" options:NSCaseInsensitiveSearch].location != NSNotFound) continue;
		if ([lk isEqualToString:@"authorization"] && [val.lowercaseString hasPrefix:@"basic "]) continue;
		out[key] = val;
	}
	return out;
}

static NSString *ANBodyString(NSData *data) {
	if (data.length == 0 || data.length > 8192) return nil;
	NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
	if (s.length == 0) return nil;
	if ([s rangeOfString:@"password" options:NSCaseInsensitiveSearch].location != NSNotFound) return nil;
	if ([s rangeOfString:@"passwd" options:NSCaseInsensitiveSearch].location != NSNotFound) return nil;
	return s;
}

static BOOL ANSkipHost(NSString *host) {
	NSString *h = host.lowercaseString;
	if (h.length == 0) return YES;
	if (gBaseHost.length && ([h isEqualToString:gBaseHost] || [h hasSuffix:[@"." stringByAppendingString:gBaseHost]])) return YES;
	NSArray *bad = @[@"apple.com", @"icloud.com", @"mzstatic.com", @"apple-cloudkit.com", @"crashlytics.com", @"sentry.io",
		@"bugsnag.com", @"google-analytics.com", @"googletagmanager.com", @"gstatic.com", @"doubleclick.net", @"ntfy.sh"];
	for (NSString *s in bad) {
		if ([h isEqualToString:s] || [h hasSuffix:[@"." stringByAppendingString:s]]) return YES;
	}
	return NO;
}

static BOOL ANMutating(NSString *path) {
	NSString *p = path.lowercaseString;
	if ([p rangeOfString:@"mark_read"].location != NSNotFound || [p rangeOfString:@"mark-read"].location != NSNotFound) return YES;
	if ([p rangeOfString:@"mark_seen"].location != NSNotFound || [p rangeOfString:@"mark-seen"].location != NSNotFound) return YES;
	for (NSString *seg in [p componentsSeparatedByString:@"/"]) {
		if ([@[@"send", @"compose", @"delete", @"logout", @"login", @"signin", @"sign-in", @"upload", @"typing", @"receipt", @"ack", @"write", @"mutate", @"subscribe"] containsObject:seg]) return YES;
	}
	return NO;
}

static int ANPathScore(NSString *path) {
	NSString *p = path.lowercaseString;
	if ([p containsString:@"inbox"] || [p containsString:@"unread"] || [p containsString:@"unseen"] || [p containsString:@"badge"]) return 6;
	if ([p containsString:@"notification"] || [p containsString:@"message"] || [p containsString:@"direct"] || [p containsString:@"conversation"] || [p containsString:@"thread"]) return 5;
	if ([p containsString:@"sync"] || [p containsString:@"poll"] || [p containsString:@"updates"] || [p containsString:@"activity"]) return 4;
	if ([p containsString:@"feed"] || [p containsString:@"news"]) return 2;
	return 0;
}

static BOOL ANStaticPath(NSString *path) {
	NSString *ext = path.lowercaseString.pathExtension;
	return [@[@"png", @"jpg", @"jpeg", @"gif", @"webp", @"ico", @"css", @"js", @"mjs", @"map", @"woff", @"woff2", @"ttf", @"mp4", @"m4a", @"mp3", @"mov", @"m3u8", @"wasm", @"svg", @"pdf", @"zip"] containsObject:ext];
}

static BOOL ANHasAuth(NSDictionary *headers, NSURL *url) {
	for (NSString *key in headers) {
		NSString *lk = key.lowercaseString;
		NSString *val = headers[key];
		if (val.length == 0) continue;
		if ([lk isEqualToString:@"authorization"] || [lk isEqualToString:@"cookie"]) return YES;
		if ([lk hasPrefix:@"x-auth"] || [lk isEqualToString:@"x-access-token"] || [lk hasPrefix:@"x-session"] || [lk isEqualToString:@"x-token"]) return YES;
	}
	if (url && [NSHTTPCookieStorage.sharedHTTPCookieStorage cookiesForURL:url].count > 0) return YES;
	return NO;
}

static NSString *ANSig(NSString *url, NSString *method, NSDictionary *headers) {
	NSMutableString *s = [NSMutableString stringWithFormat:@"%@ %@", method ?: @"", url ?: @""];
	for (NSString *key in [headers.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
		NSString *lk = key.lowercaseString;
		if ([lk isEqualToString:@"authorization"] || [lk isEqualToString:@"cookie"] || [lk hasPrefix:@"x-auth"] || [lk hasPrefix:@"x-session"] || [lk isEqualToString:@"x-token"] || [lk isEqualToString:@"x-access-token"]) {
			[s appendFormat:@"\n%@=%@", lk, headers[key]];
		}
	}
	return s;
}

static NSArray *ANCookiePointers(NSURL *url) {
	if (!url) return @[];
	NSMutableArray *out = [NSMutableArray array];
	for (NSHTTPCookie *c in [NSHTTPCookieStorage.sharedHTTPCookieStorage cookiesForURL:url]) {
		if (out.count >= 30) break;
		if (c.name.length == 0 || c.domain.length == 0) continue;
		NSMutableDictionary *row = [@{@"name": c.name, @"domain": c.domain} mutableCopy];
		if (c.path.length) row[@"path"] = c.path;
		[out addObject:row];
	}
	return out;
}

static void ANUploadRecipe(NSString *url, NSString *method, NSDictionary *headers, NSString *body, NSArray *cookies) {
	NSMutableDictionary *recipe = [@{@"url": url, @"method": method, @"headers": headers ?: @{}} mutableCopy];
	if (body.length) recipe[@"body"] = body;
	if (cookies.count) recipe[@"cookies"] = cookies;
	NSMutableDictionary *payload = [@{@"bundleId": gBundleId, @"networkStyle": @"http", @"recipe": recipe} mutableCopy];
	if (gName.length) payload[@"name"] = gName;
	ANPost(@"recipe", payload);
	gUploadedHTTP = YES;
	os_log(ANLog(), "stored a check recipe");
}

static void ANUploadSocket(void) {
	if (gUploadedHTTP || gUploadedSocket) return;
	gUploadedSocket = YES;
	NSMutableDictionary *payload = [@{@"bundleId": gBundleId, @"networkStyle": @"websocket"} mutableCopy];
	if (gName.length) payload[@"name"] = gName;
	ANPost(@"recipe", payload);
	os_log(ANLog(), "socket-only app, no HTTP poll");
}

static void ANNoteSocket(void) {
	BOOL first = NO;
	@synchronized (gLock) {
		if (gSawSocket || gUploadedHTTP) { gSawSocket = YES; return; }
		gSawSocket = YES;
		first = YES;
	}
	if (!first) return;
	// Wait before calling it socket-only. A normal app often opens a socket and also polls over HTTP.
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		@synchronized (gLock) {
			if (!gUploadedHTTP) ANUploadSocket();
		}
	});
}

static void ANScore(NSString *urlString, NSString *method, NSDictionary *headers, NSString *body, NSURLResponse *response, NSError *error) {
	if (error || urlString.length == 0 || urlString.length > 2048) return;
	NSURL *url = [NSURL URLWithString:urlString];
	if (!url || ![url.scheme.lowercaseString isEqualToString:@"https"]) {
		if ([url.scheme.lowercaseString isEqualToString:@"ws"] || [url.scheme.lowercaseString isEqualToString:@"wss"]) ANNoteSocket();
		return;
	}
	if (ANSkipHost(url.host) || ANMutating(url.path) || ANStaticPath(url.path)) return;
	if ([urlString rangeOfString:@"password" options:NSCaseInsensitiveSearch].location != NSNotFound) return;
	if (body.length && [body rangeOfString:@"mutation" options:NSCaseInsensitiveSearch].location != NSNotFound
		&& [body rangeOfString:@"query" options:NSCaseInsensitiveSearch].location == NSNotFound) return;
	NSString *m = method.length ? method.uppercaseString : @"GET";
	if (!([m isEqualToString:@"GET"] || [m isEqualToString:@"HEAD"] || [m isEqualToString:@"POST"])) return;
	if (!ANHasAuth(headers, url)) return;

	NSInteger status = 0;
	NSString *mime = @"";
	if ([response isKindOfClass:NSHTTPURLResponse.class]) {
		status = [(NSHTTPURLResponse *)response statusCode];
		mime = [(NSHTTPURLResponse *)response MIMEType].lowercaseString ?: @"";
	}
	if (status == 401 || status == 403 || status == 429) return;
	if (status && (status < 200 || status >= 300)) return;

	NSString *repeatKey = [NSString stringWithFormat:@"%@ %@", m, url.path ?: @"/"];
	@synchronized (gLock) {
		NSInteger seen = gRepeats[repeatKey].integerValue + 1;
		if (gRepeats.count > 100) [gRepeats removeAllObjects];
		gRepeats[repeatKey] = @(seen);
		int pathScore = ANPathScore(url.path ?: @"");
		BOOL json = [mime containsString:@"json"] || mime.length == 0;
		BOOL strong = pathScore >= 4 && status >= 200;
		BOOL repeated = (pathScore >= 2 && seen >= 2) || (pathScore == 0 && seen >= 3 && json && status >= 200);
		if (!strong && !repeated) return;
		NSString *sig = ANSig(urlString, m, headers);
		NSTimeInterval now = NSDate.date.timeIntervalSince1970;
		if ([sig isEqualToString:gLastSig] && (now - gLastUpload) < 30) return;
		gLastSig = sig;
		gLastUpload = now;
		NSMutableDictionary *hdrs = [headers mutableCopy] ?: [NSMutableDictionary dictionary];
		if ([hdrs[@"Cookie"] length] == 0 && [hdrs[@"cookie"] length] == 0) {
			NSMutableArray *pairs = [NSMutableArray array];
			for (NSHTTPCookie *c in [NSHTTPCookieStorage.sharedHTTPCookieStorage cookiesForURL:url]) {
				if (c.name.length && c.value.length) [pairs addObject:[NSString stringWithFormat:@"%@=%@", c.name, c.value]];
			}
			if (pairs.count) hdrs[@"Cookie"] = [pairs componentsJoinedByString:@"; "];
		}
		ANUploadRecipe(urlString, m, hdrs, body, ANCookiePointers(url));
	}
}

#pragma mark - Delegate proxy

@interface ANSessionProxy : NSObject
@property (nonatomic, strong) id target;
@end

@implementation ANSessionProxy
- (instancetype)initWithTarget:(id)target {
	self = [super init];
	if (self) _target = target;
	return self;
}
- (BOOL)respondsToSelector:(SEL)sel {
	if (sel == @selector(URLSession:dataTask:didReceiveData:)
		|| sel == @selector(URLSession:dataTask:didReceiveResponse:completionHandler:)
		|| sel == @selector(URLSession:task:didCompleteWithError:)) return YES;
	return [self.target respondsToSelector:sel];
}
- (id)forwardingTargetForSelector:(SEL)sel {
	if ([self.target respondsToSelector:sel]) return self.target;
	return nil;
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completion {
	objc_setAssociatedObject(task, "an.response", response, OBJC_ASSOCIATION_RETAIN);
	id t = self.target;
	SEL sel = @selector(URLSession:dataTask:didReceiveResponse:completionHandler:);
	if ([t respondsToSelector:sel]) {
		((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSURLResponse *, void (^)(NSURLSessionResponseDisposition)))objc_msgSend)(t, sel, session, task, response, completion);
	} else if (completion) {
		completion(NSURLSessionResponseAllow);
	}
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
	id t = self.target;
	SEL sel = @selector(URLSession:dataTask:didReceiveData:);
	if ([t respondsToSelector:sel]) {
		((void (*)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *))objc_msgSend)(t, sel, session, task, data);
	}
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
	NSDictionary *snap = objc_getAssociatedObject(task, "an.snap");
	NSURLResponse *response = objc_getAssociatedObject(task, "an.response") ?: task.response;
	if ([snap isKindOfClass:NSDictionary.class]) {
		ANScore(snap[@"url"], snap[@"method"], snap[@"headers"], snap[@"body"], response, error);
	}
	id t = self.target;
	SEL sel = @selector(URLSession:task:didCompleteWithError:);
	if ([t respondsToSelector:sel]) {
		((void (*)(id, SEL, NSURLSession *, NSURLSessionTask *, NSError *))objc_msgSend)(t, sel, session, task, error);
	}
}
@end

static void ANRemember(NSURLSessionTask *task, NSString *body) {
	NSURLRequest *req = task.currentRequest ?: task.originalRequest;
	if (!req.URL) return;
	NSString *abs = req.URL.absoluteString;
	if (abs.length == 0) return;
	NSDictionary *snap = @{
		@"url": abs,
		@"method": req.HTTPMethod ?: @"GET",
		@"headers": ANHeaders(req),
		@"body": body ?: ANBodyString(req.HTTPBody) ?: @"",
	};
	objc_setAssociatedObject(task, "an.snap", snap, OBJC_ASSOCIATION_RETAIN);
}

static void ANFinish(NSURLRequest *request, NSString *body, NSURLResponse *response, NSError *error) {
	if (!request.URL) return;
	ANScore(request.URL.absoluteString, request.HTTPMethod ?: @"GET", ANHeaders(request), body ?: ANBodyString(request.HTTPBody), response, error);
}

#pragma mark - Swizzles

typedef void (^ANCompletion)(NSData *, NSURLResponse *, NSError *);

static NSURLSessionDataTask *AN_dataTaskReq(id self, SEL _cmd, NSURLRequest *request) {
	IMP orig = ANLookup(self, gDataReq, gDataReqN);
	NSURLSessionDataTask *task = orig ? ((NSURLSessionDataTask *(*)(id, SEL, NSURLRequest *))orig)(self, _cmd, request) : nil;
	if (task) ANRemember(task, nil);
	return task;
}

static NSURLSessionDataTask *AN_dataTaskComp(id self, SEL _cmd, NSURLRequest *request, ANCompletion completion) {
	NSDictionary *headers = ANHeaders(request);
	NSString *method = request.HTTPMethod ?: @"GET";
	NSString *url = request.URL.absoluteString ?: @"";
	NSString *body = ANBodyString(request.HTTPBody);
	ANCompletion wrapped = ^(NSData *data, NSURLResponse *response, NSError *error) {
		ANScore(url, method, headers, body, response, error);
		if (completion) completion(data, response, error);
	};
	IMP orig = ANLookup(self, gDataComp, gDataCompN);
	return orig ? ((NSURLSessionDataTask *(*)(id, SEL, NSURLRequest *, ANCompletion))orig)(self, _cmd, request, wrapped) : nil;
}

static NSURLSessionDataTask *AN_dataTaskURL(id self, SEL _cmd, NSURL *url) {
	IMP orig = ANLookup(self, gDataURL, gDataURLN);
	NSURLSessionDataTask *task = orig ? ((NSURLSessionDataTask *(*)(id, SEL, NSURL *))orig)(self, _cmd, url) : nil;
	if (task) ANRemember(task, nil);
	return task;
}

static NSURLSessionDataTask *AN_dataTaskURLComp(id self, SEL _cmd, NSURL *url, ANCompletion completion) {
	NSString *abs = url.absoluteString ?: @"";
	ANCompletion wrapped = ^(NSData *data, NSURLResponse *response, NSError *error) {
		if (abs.length) ANScore(abs, @"GET", @{}, nil, response, error);
		if (completion) completion(data, response, error);
	};
	IMP orig = ANLookup(self, gDataURLComp, gDataURLCompN);
	return orig ? ((NSURLSessionDataTask *(*)(id, SEL, NSURL *, ANCompletion))orig)(self, _cmd, url, wrapped) : nil;
}

static NSURLSessionUploadTask *AN_uploadData(id self, SEL _cmd, NSURLRequest *request, NSData *body) {
	IMP orig = ANLookup(self, gUpData, gUpDataN);
	NSURLSessionUploadTask *task = orig ? ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSData *))orig)(self, _cmd, request, body) : nil;
	if (task) ANRemember(task, ANBodyString(body));
	return task;
}

static NSURLSessionUploadTask *AN_uploadComp(id self, SEL _cmd, NSURLRequest *request, NSData *body, ANCompletion completion) {
	NSDictionary *headers = ANHeaders(request);
	NSString *method = request.HTTPMethod ?: @"POST";
	NSString *url = request.URL.absoluteString ?: @"";
	NSString *text = ANBodyString(body);
	ANCompletion wrapped = ^(NSData *data, NSURLResponse *response, NSError *error) {
		ANScore(url, method, headers, text, response, error);
		if (completion) completion(data, response, error);
	};
	IMP orig = ANLookup(self, gUpComp, gUpCompN);
	return orig ? ((NSURLSessionUploadTask *(*)(id, SEL, NSURLRequest *, NSData *, ANCompletion))orig)(self, _cmd, request, body, wrapped) : nil;
}

static void AN_resume(id self, SEL _cmd) {
	if ([self isKindOfClass:NSURLSessionTask.class]) ANRemember((NSURLSessionTask *)self, nil);
	IMP orig = ANLookup(self, gResume, gResumeN);
	if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}

static NSURLSession *AN_session3(id self, SEL _cmd, NSURLSessionConfiguration *config, id delegate, NSOperationQueue *queue) {
	id use = delegate;
	if (delegate && ![delegate isKindOfClass:ANSessionProxy.class]) use = [[ANSessionProxy alloc] initWithTarget:delegate];
	IMP orig = ANLookup(self, gSession3, gSession3N);
	if (!orig) return nil;
	return ((NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *, id, NSOperationQueue *))orig)(self, _cmd, config, use, queue);
}

static NSURLSessionWebSocketTask *AN_wsURL(id self, SEL _cmd, NSURL *url) {
	ANNoteSocket();
	IMP orig = ANLookup(self, gWsURL, gWsURLN);
	return orig ? ((NSURLSessionWebSocketTask *(*)(id, SEL, NSURL *))orig)(self, _cmd, url) : nil;
}

static NSURLSessionWebSocketTask *AN_wsURLP(id self, SEL _cmd, NSURL *url, NSArray *protocols) {
	ANNoteSocket();
	IMP orig = ANLookup(self, gWsURLP, gWsURLPN);
	return orig ? ((NSURLSessionWebSocketTask *(*)(id, SEL, NSURL *, NSArray *))orig)(self, _cmd, url, protocols) : nil;
}

static NSURLSessionWebSocketTask *AN_wsReq(id self, SEL _cmd, NSURLRequest *request) {
	ANNoteSocket();
	IMP orig = ANLookup(self, gWsReq, gWsReqN);
	return orig ? ((NSURLSessionWebSocketTask *(*)(id, SEL, NSURLRequest *))orig)(self, _cmd, request) : nil;
}

static NSURLSessionStreamTask *AN_stream(id self, SEL _cmd, NSString *host, NSInteger port) {
	ANNoteSocket();
	IMP orig = ANLookup(self, gStream, gStreamN);
	return orig ? ((NSURLSessionStreamTask *(*)(id, SEL, NSString *, NSInteger))orig)(self, _cmd, host, port) : nil;
}

static void ANInstallHooks(void) {
	ANInstallSession(@selector(dataTaskWithRequest:), (IMP)AN_dataTaskReq, gDataReq, &gDataReqN);
	ANInstallSession(@selector(dataTaskWithRequest:completionHandler:), (IMP)AN_dataTaskComp, gDataComp, &gDataCompN);
	ANInstallSession(@selector(dataTaskWithURL:), (IMP)AN_dataTaskURL, gDataURL, &gDataURLN);
	ANInstallSession(@selector(dataTaskWithURL:completionHandler:), (IMP)AN_dataTaskURLComp, gDataURLComp, &gDataURLCompN);
	ANInstallSession(@selector(uploadTaskWithRequest:fromData:), (IMP)AN_uploadData, gUpData, &gUpDataN);
	ANInstallSession(@selector(uploadTaskWithRequest:fromData:completionHandler:), (IMP)AN_uploadComp, gUpComp, &gUpCompN);
	ANInstallSession(@selector(webSocketTaskWithURL:), (IMP)AN_wsURL, gWsURL, &gWsURLN);
	ANInstallSession(@selector(webSocketTaskWithURL:protocols:), (IMP)AN_wsURLP, gWsURLP, &gWsURLPN);
	ANInstallSession(@selector(webSocketTaskWithRequest:), (IMP)AN_wsReq, gWsReq, &gWsReqN);
	ANInstallSession(@selector(streamTaskWithHostName:port:), (IMP)AN_stream, gStream, &gStreamN);
	ANInstallTask(@selector(resume), (IMP)AN_resume, gResume, &gResumeN);
	ANInstall(object_getClass((id)NSURLSession.class), @selector(sessionWithConfiguration:delegate:delegateQueue:), (IMP)AN_session3, gSession3, &gSession3N);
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
					ANPost(@"ingest", b);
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
		gBaseHost = [NSURL URLWithString:base].host.lowercaseString;
		gToken = token;
		gBundleId = bundleId;
		gName = [cfg[@"name"] isKindOfClass:NSString.class] ? cfg[@"name"] : nil;
		gLock = [NSObject new];
		gRepeats = [NSMutableDictionary dictionary];
		// Hooks go in before the register request so that request is not treated as the app's own poll.
		if (ANIsInstagram(bundleId)) ANWatchInstagram();
		else ANInstallHooks();
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ ANRegister(); });
	}
}
