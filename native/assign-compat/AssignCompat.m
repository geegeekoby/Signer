//
//  AssignCompat.m — Assign (GPL-3.0-or-later)
//
//  Injected into an app signed without an entitlement a free account can't grant.
//  Assign writes AssignCompat.plist next to the executable listing which of those
//  calls to soften. Each hook checks the process's own entitlements again and does
//  nothing when the entitlement is actually present. No jailbreak and no ElleKit:
//  these are ordinary Objective-C methods, replaced in this process only.
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/log.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <stdlib.h>
#import <limits.h>

static NSDictionary *gConfig;
static BOOL gWantSiri;
static BOOL gWantGroups;
static BOOL gWantPush;
static BOOL gWantCloud;

static os_log_t ACLog(void) {
	static os_log_t log;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		log = os_log_create("com.geegeekoby.assign.compat", "compat");
	});
	return log;
}

static NSError *ACError(NSString *text) {
	return [NSError errorWithDomain:@"com.geegeekoby.assign.compat" code:1 userInfo:@{
		NSLocalizedDescriptionKey: text ?: @""
	}];
}

#pragma mark - Entitlements already on this process

typedef void *ACSecTaskRef;
typedef ACSecTaskRef (*ACSecTaskCreateFn)(CFAllocatorRef);
typedef CFTypeRef (*ACSecTaskCopyFn)(ACSecTaskRef, CFStringRef, CFErrorRef *);
static ACSecTaskCreateFn ac_secCreate;
static ACSecTaskCopyFn ac_secCopy;

static void ACLoadSecTask(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		ac_secCreate = (ACSecTaskCreateFn)dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
		ac_secCopy = (ACSecTaskCopyFn)dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
		if (!ac_secCreate || !ac_secCopy) {
			void *handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
			if (handle) {
				if (!ac_secCreate) ac_secCreate = (ACSecTaskCreateFn)dlsym(handle, "SecTaskCreateFromSelf");
				if (!ac_secCopy) ac_secCopy = (ACSecTaskCopyFn)dlsym(handle, "SecTaskCopyValueForEntitlement");
			}
		}
	});
}

/// YES only when this process was really granted the entitlement. Unknown (SecTask
/// unavailable) is treated as absent, because Assign already recorded the strip.
static BOOL ACEntitlementPresent(NSString *key) {
	ACLoadSecTask();
	if (!ac_secCreate || !ac_secCopy || key.length == 0) return NO;
	ACSecTaskRef task = ac_secCreate(NULL);
	if (!task) return NO;
	CFTypeRef value = ac_secCopy(task, (__bridge CFStringRef)key, NULL);
	CFRelease(task);
	if (!value) return NO;
	BOOL present = YES;
	CFTypeID type = CFGetTypeID(value);
	if (type == CFBooleanGetTypeID()) present = CFBooleanGetValue(value);
	else if (type == CFStringGetTypeID()) present = CFStringGetLength(value) > 0;
	else if (type == CFArrayGetTypeID()) present = CFArrayGetCount(value) > 0;
	CFRelease(value);
	return present;
}

#pragma mark - Config

static NSString *ACExecutablePath(void) {
	char buf[PATH_MAX];
	uint32_t size = (uint32_t)sizeof(buf);
	if (_NSGetExecutablePath(buf, &size) != 0) return nil;
	char resolved[PATH_MAX];
	if (realpath(buf, resolved)) return [NSString stringWithUTF8String:resolved];
	return [NSString stringWithUTF8String:buf];
}

static NSDictionary *ACLoadConfig(void) {
	NSString *exe = ACExecutablePath();
	if (exe.length == 0) return @{};
	NSString *plist = [[exe stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"AssignCompat.plist"];
	NSDictionary *cfg = [NSDictionary dictionaryWithContentsOfFile:plist];
	return [cfg isKindOfClass:[NSDictionary class]] ? cfg : @{};
}

#pragma mark - Method replacement (does not message the class, so +initialize cannot abort first)

static BOOL ACReplaceOn(Class cls, SEL sel, IMP imp) {
	if (!cls || !sel || !imp) return NO;
	unsigned int count = 0;
	Method *methods = class_copyMethodList(cls, &count);
	BOOL replaced = NO;
	for (unsigned int i = 0; i < count; i++) {
		if (method_getName(methods[i]) == sel) {
			method_setImplementation(methods[i], imp);
			replaced = YES;
			break;
		}
	}
	free(methods);
	return replaced;
}

static BOOL ACReplaceInstance(Class cls, SEL sel, IMP imp) {
	return ACReplaceOn(cls, sel, imp);
}

static BOOL ACReplaceClass(Class cls, SEL sel, IMP imp) {
	return ACReplaceOn(object_getClass((id)cls), sel, imp);
}

#pragma mark - Siri / Intents

static void ac_setVocab(id self, SEL _cmd, id strings, NSInteger type) {
	(void)self; (void)strings; (void)type;
	static BOOL logged;
	if (!logged) {
		logged = YES;
		os_log(ACLog(), "INVocabulary vocabulary update ignored: com.apple.developer.siri is missing");
	}
}

static void ac_removeVocab(id self, SEL _cmd) {
	(void)self; (void)_cmd;
	static BOOL logged;
	if (!logged) {
		logged = YES;
		os_log(ACLog(), "INVocabulary removeAllVocabularyStrings ignored: com.apple.developer.siri is missing");
	}
}

static void ac_removeVocabTypes(id self, SEL _cmd, id types) {
	(void)self; (void)types;
	static BOOL logged;
	if (!logged) {
		logged = YES;
		os_log(ACLog(), "INVocabulary removeAllVocabularyStringsOfTypes ignored: com.apple.developer.siri is missing");
	}
}

static void ac_requestAuth(id self, SEL _cmd, void (^handler)(NSInteger status)) {
	(void)self; (void)_cmd;
	os_log(ACLog(), "INPreferences requestSiriAuthorization reporting denied: com.apple.developer.siri is missing");
	if (handler) dispatch_async(dispatch_get_main_queue(), ^{ handler(2); });
}

static NSInteger ac_authStatus(id self, SEL _cmd) {
	(void)self; (void)_cmd;
	return 2;
}

static void ac_donate(id self, SEL _cmd, void (^completion)(NSError *error)) {
	(void)self; (void)_cmd;
	static BOOL logged;
	if (!logged) {
		logged = YES;
		os_log(ACLog(), "INInteraction donate ignored: com.apple.developer.siri is missing");
	}
	if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
}

static void ac_donateAll(id self, SEL _cmd, id interactions, void (^completion)(NSError *error)) {
	(void)self; (void)interactions;
	ac_donate(self, _cmd, completion);
}

static BOOL gVocabHooked;
static BOOL gPrefsHooked;
static BOOL gDonateHooked;

static void ACHookSiri(void) {
	if (!gVocabHooked) {
		Class vocab = objc_getClass("INVocabulary");
		if (vocab) {
			gVocabHooked = YES;
			NSMutableArray *notes = [NSMutableArray array];
			if (ACReplaceInstance(vocab, sel_registerName("setVocabularyStrings:ofType:"), (IMP)ac_setVocab))
				[notes addObject:@"setVocabularyStrings:ofType:"];
			if (ACReplaceInstance(vocab, sel_registerName("setVocabulary:ofType:"), (IMP)ac_setVocab))
				[notes addObject:@"setVocabulary:ofType:"];
			if (ACReplaceInstance(vocab, sel_registerName("removeAllVocabularyStrings"), (IMP)ac_removeVocab))
				[notes addObject:@"removeAllVocabularyStrings"];
			if (ACReplaceInstance(vocab, sel_registerName("removeAllVocabularyStringsOfTypes:"), (IMP)ac_removeVocabTypes))
				[notes addObject:@"removeAllVocabularyStringsOfTypes:"];
			os_log(ACLog(), "Siri vocabulary shimmed: %{public}@", notes.count ? [notes componentsJoinedByString:@", "] : @"no matching methods");
		}
	}
	if (!gPrefsHooked) {
		Class prefs = objc_getClass("INPreferences");
		if (prefs) {
			gPrefsHooked = YES;
			NSMutableArray *notes = [NSMutableArray array];
			if (ACReplaceClass(prefs, sel_registerName("requestSiriAuthorization:"), (IMP)ac_requestAuth))
				[notes addObject:@"requestSiriAuthorization:"];
			if (ACReplaceClass(prefs, sel_registerName("siriAuthorizationStatus"), (IMP)ac_authStatus))
				[notes addObject:@"siriAuthorizationStatus"];
			os_log(ACLog(), "Siri authorization shimmed: %{public}@", notes.count ? [notes componentsJoinedByString:@", "] : @"no matching methods");
		}
	}
	if (!gDonateHooked) {
		Class interaction = objc_getClass("INInteraction");
		if (interaction) {
			gDonateHooked = YES;
			if (ACReplaceInstance(interaction, sel_registerName("donateInteractionWithCompletion:"), (IMP)ac_donate))
				os_log(ACLog(), "INInteraction donateInteractionWithCompletion shimmed");
			if (ACReplaceClass(interaction, sel_registerName("donateInteractions:completion:"), (IMP)ac_donateAll))
				os_log(ACLog(), "INInteraction donateInteractions shimmed");
		}
	}
}

#pragma mark - App groups

static char kACStore;
static char kACFile;
static char kACRegistered;

static NSURL *(*ac_origContainer)(id, SEL, NSString *);
static id (*ac_origInitSuite)(id, SEL, NSString *);

static NSURL *ACGroupDirectory(NSString *identifier) {
	if (identifier.length == 0 || [identifier containsString:@"/"] || [identifier containsString:@".."]) return nil;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *base = [fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
	if (!base) base = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
	NSURL *dir = [[[base URLByAppendingPathComponent:@"AssignCompat" isDirectory:YES]
				   URLByAppendingPathComponent:@"AppGroups" isDirectory:YES]
				  URLByAppendingPathComponent:identifier isDirectory:YES];
	NSURL *prefs = [dir URLByAppendingPathComponent:@"Library/Preferences" isDirectory:YES];
	[fm createDirectoryAtURL:prefs withIntermediateDirectories:YES attributes:nil error:NULL];
	return dir;
}

static BOOL ACIsGroupSuite(NSString *suite) {
	if (suite.length == 0) return NO;
	if ([suite hasPrefix:@"group."]) return YES;
	NSArray *groups = gConfig[@"groups"];
	return [groups isKindOfClass:[NSArray class]] && [groups containsObject:suite];
}

@interface AssignCompatDefaults : NSUserDefaults
@end

@implementation AssignCompatDefaults

- (NSMutableDictionary *)ac_store {
	NSMutableDictionary *store = objc_getAssociatedObject(self, &kACStore);
	if (store) return store;
	NSURL *file = objc_getAssociatedObject(self, &kACFile);
	NSDictionary *disk = file ? [NSDictionary dictionaryWithContentsOfURL:file] : nil;
	store = disk ? [disk mutableCopy] : [NSMutableDictionary dictionary];
	objc_setAssociatedObject(self, &kACStore, store, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	return store;
}

- (NSMutableDictionary *)ac_registered {
	NSMutableDictionary *registered = objc_getAssociatedObject(self, &kACRegistered);
	if (registered) return registered;
	registered = [NSMutableDictionary dictionary];
	objc_setAssociatedObject(self, &kACRegistered, registered, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	return registered;
}

- (void)ac_write {
	NSURL *file = objc_getAssociatedObject(self, &kACFile);
	if (!file) return;
	NSDictionary *store = [self ac_store];
	NSData *data = [NSPropertyListSerialization dataWithPropertyList:store format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
	if (data) [data writeToURL:file options:NSDataWritingAtomic error:NULL];
}

- (id)objectForKey:(NSString *)key {
	if (key.length == 0) return nil;
	@synchronized (self) {
		id value = [self ac_store][key];
		if (value) return value;
		return [self ac_registered][key];
	}
}

- (void)setObject:(id)value forKey:(NSString *)key {
	if (key.length == 0) return;
	if (!value) {
		[self removeObjectForKey:key];
		return;
	}
	@synchronized (self) {
		[self ac_store][key] = value;
		[self ac_write];
	}
}

- (void)removeObjectForKey:(NSString *)key {
	if (key.length == 0) return;
	@synchronized (self) {
		[[self ac_store] removeObjectForKey:key];
		[self ac_write];
	}
}

- (void)registerDefaults:(NSDictionary *)registrationDictionary {
	if (![registrationDictionary isKindOfClass:[NSDictionary class]]) return;
	@synchronized (self) {
		NSMutableDictionary *registered = [self ac_registered];
		for (id key in registrationDictionary) {
			if (registered[key] == nil) registered[key] = registrationDictionary[key];
		}
	}
}

- (NSDictionary *)dictionaryRepresentation {
	@synchronized (self) {
		NSMutableDictionary *all = [[self ac_registered] mutableCopy] ?: [NSMutableDictionary dictionary];
		[all addEntriesFromDictionary:[self ac_store]];
		return all;
	}
}

- (BOOL)synchronize {
	@synchronized (self) { [self ac_write]; }
	return YES;
}

- (NSString *)stringForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	return [obj isKindOfClass:[NSString class]] ? obj : nil;
}
- (NSArray *)arrayForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	return [obj isKindOfClass:[NSArray class]] ? obj : nil;
}
- (NSDictionary *)dictionaryForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}
- (NSData *)dataForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	return [obj isKindOfClass:[NSData class]] ? obj : nil;
}
- (NSArray<NSString *> *)stringArrayForKey:(NSString *)key {
	NSArray *array = [self arrayForKey:key];
	for (id item in array) if (![item isKindOfClass:[NSString class]]) return nil;
	return array;
}
- (NSInteger)integerForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	return [obj respondsToSelector:@selector(integerValue)] ? [obj integerValue] : 0;
}
- (float)floatForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	return [obj respondsToSelector:@selector(floatValue)] ? [obj floatValue] : 0;
}
- (double)doubleForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	return [obj respondsToSelector:@selector(doubleValue)] ? [obj doubleValue] : 0;
}
- (BOOL)boolForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	return [obj respondsToSelector:@selector(boolValue)] ? [obj boolValue] : NO;
}
- (NSURL *)URLForKey:(NSString *)key {
	id obj = [self objectForKey:key];
	if ([obj isKindOfClass:[NSURL class]]) return obj;
	if ([obj isKindOfClass:[NSString class]]) return [NSURL URLWithString:obj];
	return nil;
}
- (void)setInteger:(NSInteger)value forKey:(NSString *)key { [self setObject:@(value) forKey:key]; }
- (void)setFloat:(float)value forKey:(NSString *)key { [self setObject:@(value) forKey:key]; }
- (void)setDouble:(double)value forKey:(NSString *)key { [self setObject:@(value) forKey:key]; }
- (void)setBool:(BOOL)value forKey:(NSString *)key { [self setObject:@(value) forKey:key]; }
- (void)setURL:(NSURL *)url forKey:(NSString *)key { [self setObject:url.absoluteString forKey:key]; }
- (id)valueForKey:(NSString *)key { return [self objectForKey:key]; }
- (void)setValue:(id)value forKey:(NSString *)key {
	if (value) [self setObject:value forKey:key];
	else [self removeObjectForKey:key];
}

@end

static void ACAttachDefaults(id obj, NSURL *dir, NSString *suite) {
	NSString *safe = [[suite stringByReplacingOccurrencesOfString:@"/" withString:@"_"] stringByAppendingPathExtension:@"plist"];
	NSURL *file = [[dir URLByAppendingPathComponent:@"Library/Preferences" isDirectory:YES] URLByAppendingPathComponent:safe];
	NSDictionary *disk = [NSDictionary dictionaryWithContentsOfURL:file];
	NSMutableDictionary *store = disk ? [disk mutableCopy] : [NSMutableDictionary dictionary];
	objc_setAssociatedObject(obj, &kACFile, file, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	objc_setAssociatedObject(obj, &kACStore, store, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSURL *ac_container(id self, SEL _cmd, NSString *identifier) {
	if (!gWantGroups || identifier.length == 0) {
		return ac_origContainer ? ac_origContainer(self, _cmd, identifier) : nil;
	}
	if (ac_origContainer) {
		NSURL *real = ac_origContainer(self, _cmd, identifier);
		if (real) return real;
	}
	NSURL *dir = ACGroupDirectory(identifier);
	if (!dir) return ac_origContainer ? ac_origContainer(self, _cmd, identifier) : nil;
	static BOOL logged;
	if (!logged) {
		logged = YES;
		os_log(ACLog(), "App group container is missing; using a folder inside this app");
	}
	return dir;
}

static id ac_initSuite(id self, SEL _cmd, NSString *suiteName) {
	if (!gWantGroups || !ACIsGroupSuite(suiteName)) {
		return ac_origInitSuite(self, _cmd, suiteName);
	}
	if (ac_origContainer) {
		NSURL *real = ac_origContainer([NSFileManager defaultManager], @selector(containerURLForSecurityApplicationGroupIdentifier:), suiteName);
		if (real) return ac_origInitSuite(self, _cmd, suiteName);
	}
	NSURL *dir = ACGroupDirectory(suiteName);
	NSString *safe = [@"assigncompat." stringByAppendingString:suiteName];
	id obj = ac_origInitSuite(self, _cmd, dir ? safe : suiteName);
	if (!obj || !dir) return obj;
	Class current = object_getClass(obj);
	if (current == [NSUserDefaults class]
		&& class_getInstanceSize([AssignCompatDefaults class]) == class_getInstanceSize([NSUserDefaults class])) {
		object_setClass(obj, [AssignCompatDefaults class]);
		ACAttachDefaults(obj, dir, suiteName);
		static BOOL logged;
		if (!logged) {
			logged = YES;
			os_log(ACLog(), "NSUserDefaults app-group suite is stored in the compatibility folder");
		}
		return obj;
	}
	static BOOL loggedFallback;
	if (!loggedFallback) {
		loggedFallback = YES;
		os_log(ACLog(), "NSUserDefaults app-group suite is stored in this app's preferences");
	}
	return obj;
}

static BOOL gGroupsHooked;

static void ACHookGroups(void) {
	if (gGroupsHooked) return;
	gGroupsHooked = YES;
	Class files = [NSFileManager class];
	Class defaults = [NSUserDefaults class];
	unsigned int count = 0;
	Method *methods = class_copyMethodList(files, &count);
	for (unsigned int i = 0; i < count; i++) {
		if (method_getName(methods[i]) == @selector(containerURLForSecurityApplicationGroupIdentifier:)) {
			ac_origContainer = (NSURL *(*)(id, SEL, NSString *))method_getImplementation(methods[i]);
			method_setImplementation(methods[i], (IMP)ac_container);
			os_log(ACLog(), "App group containerURLForSecurityApplicationGroupIdentifier shimmed");
			break;
		}
	}
	free(methods);
	methods = class_copyMethodList(defaults, &count);
	for (unsigned int i = 0; i < count; i++) {
		if (method_getName(methods[i]) == @selector(initWithSuiteName:)) {
			ac_origInitSuite = (id (*)(id, SEL, NSString *))method_getImplementation(methods[i]);
			method_setImplementation(methods[i], (IMP)ac_initSuite);
			os_log(ACLog(), "NSUserDefaults initWithSuiteName shimmed for app groups");
			break;
		}
	}
	free(methods);
	if (!ac_origContainer) os_log_error(ACLog(), "App group container URL method was not found");
	if (!ac_origInitSuite) os_log_error(ACLog(), "NSUserDefaults initWithSuiteName was not found");
}

#pragma mark - Push

static void (*ac_origRegister)(id, SEL);

static void ac_register(id self, SEL _cmd) {
	if (!gWantPush) {
		if (ac_origRegister) ac_origRegister(self, _cmd);
		return;
	}
	os_log(ACLog(), "registerForRemoteNotifications reporting failure: aps-environment is missing");
	NSError *error = ACError(@"Push notifications aren't available. This signing account can't grant the push entitlement.");
	dispatch_async(dispatch_get_main_queue(), ^{
		id delegate = nil;
		SEL delegateSel = sel_registerName("delegate");
		if ([self respondsToSelector:delegateSel]) {
			id (*get)(id, SEL) = (id (*)(id, SEL))(void *)[self methodForSelector:delegateSel];
			delegate = get(self, delegateSel);
		}
		SEL fail = sel_registerName("application:didFailToRegisterForRemoteNotificationsWithError:");
		if (delegate && [delegate respondsToSelector:fail]) {
			void (*fn)(id, SEL, id, NSError *) = (void (*)(id, SEL, id, NSError *))(void *)[delegate methodForSelector:fail];
			fn(delegate, fail, self, error);
		}
	});
}

static BOOL gPushHooked;

static void ACHookPush(void) {
	if (gPushHooked) return;
	Class app = objc_getClass("UIApplication");
	if (!app) return;
	gPushHooked = YES;
	if (ACReplaceInstance(app, sel_registerName("registerForRemoteNotifications"), (IMP)ac_register)) {
		os_log(ACLog(), "UIApplication registerForRemoteNotifications shimmed");
	} else {
		os_log_error(ACLog(), "registerForRemoteNotifications was not found");
	}
}

#pragma mark - iCloud / CloudKit

static char kACIdent;

static id ACGet(id obj, const char *name) {
	SEL sel = sel_registerName(name);
	if (![obj respondsToSelector:sel]) return nil;
	id (*fn)(id, SEL) = (id (*)(id, SEL))(void *)[obj methodForSelector:sel];
	return fn(obj, sel);
}

static void ACFailBlock(id block, int kind, NSError *error) {
	if (!block) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		if (kind == 0) ((void (^)(void))block)();
		else if (kind == 1) ((void (^)(id, NSError *))block)(nil, error);
		else if (kind == 2) ((void (^)(id, id, NSError *))block)(nil, nil, error);
	});
}

static void ACFailOperation(id operation) {
	if (!operation) return;
	NSError *error = ACError(@"iCloud isn't available. This signing account can't grant the iCloud entitlement.");
	BOOL specific = NO;
	id block = ACGet(operation, "modifyRecordsCompletionBlock");
	if (block) { ACFailBlock(block, 2, error); specific = YES; }
	const char *one[] = {
		"queryCompletionBlock",
		"fetchRecordsCompletionBlock",
		"modifySubscriptionsCompletionBlock",
		"fetchRecordZonesCompletionBlock",
		"modifyRecordZonesCompletionBlock",
		"fetchDatabaseChangesCompletionBlock"
	};
	for (size_t i = 0; i < sizeof(one) / sizeof(one[0]); i++) {
		id found = ACGet(operation, one[i]);
		if (found) { ACFailBlock(found, 1, error); specific = YES; }
	}
	if (!specific) ACFailBlock(ACGet(operation, "completionBlock"), 0, error);
}

static void ac_void(id self, SEL _cmd) { (void)self; (void)_cmd; }
static id ac_nil(id self, SEL _cmd) { (void)self; (void)_cmd; return nil; }
static NSInteger ac_zero(id self, SEL _cmd) { (void)self; (void)_cmd; return 0; }
static float ac_float(id self, SEL _cmd) { (void)self; (void)_cmd; return 0; }
static double ac_double(id self, SEL _cmd) { (void)self; (void)_cmd; return 0; }

static IMP ACStubForType(const char *types) {
	if (!types || !types[0]) return (IMP)ac_void;
	switch (types[0]) {
	case 'v': return (IMP)ac_void;
	case '@': case '#': case ':': case '^': case '*': return (IMP)ac_nil;
	case 'c': case 'C': case 'B': case 'i': case 's': case 'l': case 'q':
	case 'I': case 'S': case 'L': case 'Q': return (IMP)ac_zero;
	case 'f': return (IMP)ac_float;
	case 'd': return (IMP)ac_double;
	default: return NULL;
	}
}

static void ACStubInherited(Class pair, Class supercls) {
	unsigned int count = 0;
	Method *methods = class_copyMethodList(supercls, &count);
	for (unsigned int i = 0; i < count; i++) {
		const char *types = method_getTypeEncoding(methods[i]);
		IMP imp = ACStubForType(types);
		if (!imp || !types) continue;
		class_addMethod(pair, method_getName(methods[i]), imp, types);
	}
	free(methods);
}

static void ac_addOperation(id self, SEL _cmd, id operation);
static void ac_recordCompletion(id self, SEL _cmd, id recordID, void (^handler)(id record, NSError *error));
static void ac_queryCompletion(id self, SEL _cmd, id query, id zone, void (^handler)(id results, NSError *error));

static id ACDatabase(void) {
	static id db;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		Class sup = objc_getClass("CKDatabase");
		if (!sup) return;
		Class pair = objc_allocateClassPair(sup, "AssignCompatDatabase", 0);
		if (!pair) return;
		class_addMethod(pair, sel_registerName("addOperation:"), (IMP)ac_addOperation, "v@:@");
		class_addMethod(pair, sel_registerName("fetchRecordWithID:completionHandler:"), (IMP)ac_recordCompletion, "v@:@@?");
		class_addMethod(pair, sel_registerName("saveRecord:completionHandler:"), (IMP)ac_recordCompletion, "v@:@@?");
		class_addMethod(pair, sel_registerName("deleteRecordWithID:completionHandler:"), (IMP)ac_recordCompletion, "v@:@@?");
		class_addMethod(pair, sel_registerName("performQuery:inZoneWithID:completionHandler:"), (IMP)ac_queryCompletion, "v@:@@@?");
		ACStubInherited(pair, sup);
		objc_registerClassPair(pair);
		db = class_createInstance(pair, 0);
	});
	return db;
}

static void ac_addOperation(id self, SEL _cmd, id operation) {
	(void)self; (void)_cmd;
	static BOOL logged;
	if (!logged) {
		logged = YES;
		os_log(ACLog(), "CloudKit operation dropped: iCloud entitlement is missing");
	}
	ACFailOperation(operation);
}

static void ac_recordCompletion(id self, SEL _cmd, id recordID, void (^handler)(id record, NSError *error)) {
	(void)self; (void)_cmd; (void)recordID;
	if (!handler) return;
	NSError *error = ACError(@"iCloud isn't available. This signing account can't grant the iCloud entitlement.");
	dispatch_async(dispatch_get_main_queue(), ^{ handler(nil, error); });
}

static void ac_queryCompletion(id self, SEL _cmd, id query, id zone, void (^handler)(id results, NSError *error)) {
	(void)self; (void)_cmd; (void)query; (void)zone;
	if (!handler) return;
	NSError *error = ACError(@"iCloud isn't available. This signing account can't grant the iCloud entitlement.");
	dispatch_async(dispatch_get_main_queue(), ^{ handler(nil, error); });
}

static NSString *ac_containerID(id self, SEL _cmd) {
	(void)_cmd;
	return objc_getAssociatedObject(self, &kACIdent) ?: @"iCloud.local.assigncompat";
}

static id ac_database(id self, SEL _cmd) {
	(void)self; (void)_cmd;
	return ACDatabase();
}

static void ac_accountStatus(id self, SEL _cmd, void (^handler)(NSInteger status, NSError *error)) {
	(void)self; (void)_cmd;
	if (!handler) return;
	NSError *error = ACError(@"iCloud isn't available. This signing account can't grant the iCloud entitlement.");
	// CKAccountStatusNoAccount. Apps that handle "not signed into iCloud" take their offline path.
	dispatch_async(dispatch_get_main_queue(), ^{ handler(3, error); });
}

static void ac_fetchUser(id self, SEL _cmd, void (^handler)(id recordID, NSError *error)) {
	(void)self; (void)_cmd;
	ac_recordCompletion(self, _cmd, nil, handler);
}

static id ACContainer(NSString *identifier) {
	static Class pair;
	static NSMutableDictionary *map;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		map = [NSMutableDictionary dictionary];
		Class sup = objc_getClass("CKContainer");
		if (!sup) return;
		pair = objc_allocateClassPair(sup, "AssignCompatContainer", 0);
		if (!pair) return;
		class_addMethod(pair, sel_registerName("containerIdentifier"), (IMP)ac_containerID, "@@:");
		class_addMethod(pair, sel_registerName("privateCloudDatabase"), (IMP)ac_database, "@@:");
		class_addMethod(pair, sel_registerName("publicCloudDatabase"), (IMP)ac_database, "@@:");
		class_addMethod(pair, sel_registerName("sharedCloudDatabase"), (IMP)ac_database, "@@:");
		class_addMethod(pair, sel_registerName("accountStatusWithCompletionHandler:"), (IMP)ac_accountStatus, "v@:@?");
		class_addMethod(pair, sel_registerName("fetchUserRecordIDWithCompletionHandler:"), (IMP)ac_fetchUser, "v@:@?");
		class_addMethod(pair, sel_registerName("addOperation:"), (IMP)ac_addOperation, "v@:@");
		ACStubInherited(pair, sup);
		objc_registerClassPair(pair);
	});
	if (!pair) return nil;
	NSString *key = identifier ?: @"";
	@synchronized (map) {
		id existing = map[key];
		if (existing) return existing;
		id obj = class_createInstance(pair, 0);
		if (!obj) return nil;
		objc_setAssociatedObject(obj, &kACIdent, identifier ?: @"iCloud.local.assigncompat", OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		map[key] = obj;
		return obj;
	}
}

static id (*ac_origDefault)(id, SEL);
static id (*ac_origWithID)(id, SEL, NSString *);

static id ac_defaultContainer(id self, SEL _cmd) {
	if (!gWantCloud) return ac_origDefault ? ac_origDefault(self, _cmd) : nil;
	static BOOL logged;
	if (!logged) {
		logged = YES;
		os_log(ACLog(), "CKContainer defaultContainer shimmed: iCloud entitlement is missing");
	}
	return ACContainer(nil);
}

static id ac_containerWithID(id self, SEL _cmd, NSString *identifier) {
	if (!gWantCloud) return ac_origWithID ? ac_origWithID(self, _cmd, identifier) : nil;
	static BOOL logged;
	if (!logged) {
		logged = YES;
		os_log(ACLog(), "CKContainer containerWithIdentifier shimmed: iCloud entitlement is missing");
	}
	return ACContainer(identifier);
}

static BOOL gCloudHooked;

static void ACHookCloud(void) {
	if (gCloudHooked) return;
	Class container = objc_getClass("CKContainer");
	if (!container) return;
	gCloudHooked = YES;
	BOOL def = ACReplaceClass(container, sel_registerName("defaultContainer"), (IMP)ac_defaultContainer);
	BOOL named = ACReplaceClass(container, sel_registerName("containerWithIdentifier:"), (IMP)ac_containerWithID);
	os_log(ACLog(), "CloudKit shimmed: defaultContainer %{public}s, containerWithIdentifier %{public}s", def ? "yes" : "no", named ? "yes" : "no");
}

#pragma mark - Install

static void ACReadConfig(void) {
	gConfig = ACLoadConfig();
	NSArray *shim = gConfig[@"shim"];
	if (![shim isKindOfClass:[NSArray class]] || shim.count == 0) return;

	if ([shim containsObject:@"siri"]) {
		if (ACEntitlementPresent(@"com.apple.developer.siri")) {
			os_log(ACLog(), "Siri entitlement is present; not shimmed");
		} else {
			gWantSiri = YES;
		}
	}
	if ([shim containsObject:@"app-groups"]) {
		if (ACEntitlementPresent(@"com.apple.security.application-groups")) {
			os_log(ACLog(), "App group entitlement is present; not shimmed");
		} else {
			gWantGroups = YES;
		}
	}
	if ([shim containsObject:@"push"]) {
		if (ACEntitlementPresent(@"aps-environment")) {
			os_log(ACLog(), "Push entitlement is present; not shimmed");
		} else {
			gWantPush = YES;
		}
	}
	if ([shim containsObject:@"icloud"]) {
		// defaultContainer throws when the container-identifier entitlement is missing,
		// even if some other iCloud service was granted.
		if (ACEntitlementPresent(@"com.apple.developer.icloud-container-identifiers")) {
			os_log(ACLog(), "iCloud container entitlement is present; not shimmed");
		} else {
			gWantCloud = YES;
		}
	}

	NSMutableArray *on = [NSMutableArray array];
	if (gWantSiri) [on addObject:@"siri"];
	if (gWantGroups) [on addObject:@"app-groups"];
	if (gWantPush) [on addObject:@"push"];
	if (gWantCloud) [on addObject:@"icloud"];
	os_log(ACLog(), "Assign compatibility helper active: %{public}@", on.count ? [on componentsJoinedByString:@", "] : @"nothing");
}

static void ACInstall(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{ ACReadConfig(); });
	if (gWantSiri) ACHookSiri();
	if (gWantGroups) ACHookGroups();
	if (gWantPush) ACHookPush();
	if (gWantCloud) ACHookCloud();
}

static void ACOnImage(const struct mach_header *mh, intptr_t slide) {
	(void)mh; (void)slide;
	ACInstall();
}

__attribute__((constructor))
static void AssignCompatInit(void) {
	@autoreleasepool {
		ACInstall();
		_dyld_register_func_for_add_image(ACOnImage);
	}
}
