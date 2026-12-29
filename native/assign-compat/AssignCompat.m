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
#import <Security/Security.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/log.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <pthread.h>
#import <stdlib.h>
#import <string.h>
#import <limits.h>

static NSDictionary *gConfig;
static BOOL gWantSiri;
static BOOL gWantGroups;
static BOOL gWantPush;
static BOOL gWantCloud;
static BOOL gWantKeychain;
static BOOL gWantKeychainRelaxAccess;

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


#pragma mark - Keychain access groups & accessibility (GOT rebinding for sideloaded apps)

typedef OSStatus (*ACSecItemAddFn)(CFDictionaryRef, CFTypeRef *);
typedef OSStatus (*ACSecItemCopyMatchingFn)(CFDictionaryRef, CFTypeRef *);
typedef OSStatus (*ACSecItemUpdateFn)(CFDictionaryRef, CFDictionaryRef);
typedef OSStatus (*ACSecItemDeleteFn)(CFDictionaryRef);

static ACSecItemAddFn ac_orig_SecItemAdd;
static ACSecItemCopyMatchingFn ac_orig_SecItemCopyMatching;
static ACSecItemUpdateFn ac_orig_SecItemUpdate;
static ACSecItemDeleteFn ac_orig_SecItemDelete;

static NSArray<NSString *> *gAllowedKeychainGroups;
static NSString *gProcessTeamPrefix;
static NSString *gFallbackKeychainGroup;
static const void *gSelfImageHeader;
static pthread_mutex_t gKeychainRebindLock = PTHREAD_MUTEX_INITIALIZER;
static CFMutableSetRef gKeychainReboundImages;
static NSInteger gKeychainCallLogCount;
static BOOL gKeychainHooked;

static NSString *ACKeychainLogPath(void) {
	static NSString *path;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSFileManager *fm = [NSFileManager defaultManager];
		NSURL *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
		if (docs) {
			path = [docs.path stringByAppendingPathComponent:@"AssignCompat-keychain.log"];
		} else {
			NSURL *appSup = [fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
			NSString *dir = appSup ? [appSup.path stringByAppendingPathComponent:@"AssignCompat"] : NSTemporaryDirectory();
			[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
			path = [dir stringByAppendingPathComponent:@"AssignCompat-keychain.log"];
		}
		NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
		if ([attrs fileSize] > 128 * 1024) {
			[@"" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		}
	});
	return path;
}

static void ACKeychainLog(NSString *fmt, ...) {
	va_list ap;
	va_start(ap, fmt);
	NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
	va_end(ap);
	os_log(ACLog(), "keychain: %{public}@", msg);

	static dispatch_queue_t logQ;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		logQ = dispatch_queue_create("com.geegeekoby.assign.compat.kclog", DISPATCH_QUEUE_SERIAL);
	});
	NSString *path = ACKeychainLogPath();
	if (path.length == 0) return;
	NSString *line = [NSString stringWithFormat:@"[%.3f] %@\n", [[NSDate date] timeIntervalSince1970], msg];
	dispatch_async(logQ, ^{
		NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
		if (!fh) {
			[line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
			return;
		}
		[fh seekToEndOfFile];
		NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
		if (data) [fh writeData:data];
		[fh closeFile];
	});
}

static id ACCopyEntitlementValue(NSString *key) {
	ACLoadSecTask();
	if (!ac_secCreate || !ac_secCopy || key.length == 0) return nil;
	ACSecTaskRef task = ac_secCreate(NULL);
	if (!task) return nil;
	CFTypeRef value = ac_secCopy(task, (__bridge CFStringRef)key, NULL);
	CFRelease(task);
	return value ? CFBridgingRelease(value) : nil;
}

static NSString *ACTeamPrefixOf(NSString *identifier) {
	if (![identifier isKindOfClass:[NSString class]] || identifier.length <= 11) return nil;
	if ([identifier characterAtIndex:10] != '.') return nil;
	for (NSUInteger i = 0; i < 10; i++) {
		unichar c = [identifier characterAtIndex:i];
		BOOL ok = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z');
		if (!ok) return nil;
	}
	return [identifier substringToIndex:10];
}

static BOOL ACGroupMatchesPattern(NSString *group, NSString *pattern) {
	if (group.length == 0 || pattern.length == 0) return NO;
	if ([group isEqualToString:pattern]) return YES;
	if ([pattern hasSuffix:@".*"] && pattern.length > 2) {
		NSString *prefix = [pattern substringToIndex:pattern.length - 1]; // keeps trailing '.'
		return [group hasPrefix:prefix];
	}
	return NO;
}

static BOOL ACGroupIsAllowed(NSString *group) {
	if (group.length == 0 || gAllowedKeychainGroups.count == 0) return NO;
	for (NSString *pat in gAllowedKeychainGroups) {
		if (ACGroupMatchesPattern(group, pat)) return YES;
	}
	return NO;
}

static void ACLoadKeychainEntitlements(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSMutableArray<NSString *> *allowed = [NSMutableArray array];
		id kcGroups = ACCopyEntitlementValue(@"keychain-access-groups");
		if ([kcGroups isKindOfClass:[NSArray class]]) {
			for (id item in (NSArray *)kcGroups) {
				if ([item isKindOfClass:[NSString class]] && ((NSString *)item).length > 0) {
					[allowed addObject:(NSString *)item];
				}
			}
		}
		NSString *appID = ACCopyEntitlementValue(@"application-identifier");
		if ([appID isKindOfClass:[NSString class]] && appID.length > 0 && ![allowed containsObject:appID]) {
			[allowed addObject:appID];
		}
		gAllowedKeychainGroups = [allowed copy];

		NSString *prefix = ACTeamPrefixOf(appID);
		if (!prefix) {
			for (NSString *g in gAllowedKeychainGroups) {
				prefix = ACTeamPrefixOf(g);
				if (prefix) break;
			}
		}
		if (!prefix) {
			NSString *team = ACCopyEntitlementValue(@"com.apple.developer.team-identifier");
			if ([team isKindOfClass:[NSString class]] && team.length == 10) prefix = team;
		}
		gProcessTeamPrefix = prefix;

		NSString *configured = [gConfig[@"keychainGroup"] isKindOfClass:[NSString class]] ? gConfig[@"keychainGroup"] : nil;
		if (configured.length > 0 && ACGroupIsAllowed(configured)) {
			gFallbackKeychainGroup = configured;
		}
		if (!gFallbackKeychainGroup) {
			for (NSString *g in gAllowedKeychainGroups) {
				if (![g containsString:@"*"]) {
					gFallbackKeychainGroup = g;
					break;
				}
			}
		}
		if (!gFallbackKeychainGroup && [appID isKindOfClass:[NSString class]] && appID.length > 0 && ![appID containsString:@"*"]) {
			gFallbackKeychainGroup = appID;
		}

		NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"(unknown)";
		NSString *exe = [ACExecutablePath() lastPathComponent] ?: @"(unknown)";
		ACKeychainLog(@"init bid=%@ exe=%@ team=%@ allowed=[%@] fallback=%@ relax=%d",
					  bid, exe, gProcessTeamPrefix ?: @"(none)",
					  [gAllowedKeychainGroups componentsJoinedByString:@","],
					  gFallbackKeychainGroup ?: @"(strip)",
					  gWantKeychainRelaxAccess ? 1 : 0);
	});
}

/// Returns nil if unchanged, NSNull if kSecAttrAccessGroup should be stripped, or NSString replacement.
static id ACRemapAccessGroup(NSString *group) {
	if (![group isKindOfClass:[NSString class]] || group.length == 0) return nil;
	if (ACGroupIsAllowed(group)) return nil;

	NSString *foreignPrefix = ACTeamPrefixOf(group);
	if (foreignPrefix && gProcessTeamPrefix.length == 10) {
		NSString *rest = [group substringFromIndex:11];
		NSString *candidate = [NSString stringWithFormat:@"%@.%@", gProcessTeamPrefix, rest];
		if (ACGroupIsAllowed(candidate)) {
			return candidate;
		}
	}
	if (gFallbackKeychainGroup.length > 0) {
		return gFallbackKeychainGroup;
	}
	return [NSNull null];
}

static NSDictionary *ACRewriteKeychainDict(
	CFDictionaryRef dict,
	BOOL relaxAccess,
	BOOL defaultWhenUnlocked,
	NSString * __autoreleasing *origGroupOut,
	NSString * __autoreleasing *newGroupOut,
	NSString * __autoreleasing *accessChangeOut
) {
	if (!dict) return nil;
	NSDictionary *src = (__bridge NSDictionary *)dict;
	NSMutableDictionary *mut = nil;

	id groupVal = src[(__bridge id)kSecAttrAccessGroup];
	if ([groupVal isKindOfClass:[NSString class]]) {
		id mapped = ACRemapAccessGroup((NSString *)groupVal);
		if (mapped) {
			mut = [src mutableCopy];
			if (origGroupOut) *origGroupOut = (NSString *)groupVal;
			if (mapped == [NSNull null]) {
				[mut removeObjectForKey:(__bridge id)kSecAttrAccessGroup];
				if (newGroupOut) *newGroupOut = @"(stripped)";
			} else {
				mut[(__bridge id)kSecAttrAccessGroup] = mapped;
				if (newGroupOut) *newGroupOut = (NSString *)mapped;
			}
		}
	}

	if (relaxAccess && !src[(__bridge id)kSecAttrAccessControl]) {
		id acc = src[(__bridge id)kSecAttrAccessible];
		id replacement = nil;
		NSString *desc = nil;
		if (acc && CFEqual((__bridge CFTypeRef)acc, kSecAttrAccessibleWhenUnlocked)) {
			replacement = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
			desc = @"WhenUnlocked->AfterFirstUnlock";
		} else if (acc && CFEqual((__bridge CFTypeRef)acc, kSecAttrAccessibleWhenUnlockedThisDeviceOnly)) {
			replacement = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
			desc = @"WhenUnlockedThisDeviceOnly->AfterFirstUnlockThisDeviceOnly";
		} else if (!acc && defaultWhenUnlocked) {
			replacement = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
			desc = @"default->AfterFirstUnlock";
		}
		if (replacement) {
			if (!mut) mut = [src mutableCopy];
			mut[(__bridge id)kSecAttrAccessible] = replacement;
			if (accessChangeOut) *accessChangeOut = desc;
		}
	}

	return mut;
}

static void ACLogKeychainOp(const char *op, NSString *origGroup, NSString *newGroup, NSString *accessChange, OSStatus st) {
	BOOL interesting = (origGroup != nil) || (accessChange != nil) || (st != errSecSuccess && st != errSecItemNotFound);
	if (!interesting) return;
	NSInteger n = __sync_add_and_fetch(&gKeychainCallLogCount, 1);
	if (n > 60) return;
	ACKeychainLog(@"%s group=%@->%@ access=%@ status=%d",
				  op,
				  origGroup ?: @"-",
				  newGroup ?: @"-",
				  accessChange ?: @"-",
				  (int)st);
}

static OSStatus ac_hook_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
	NSString *og = nil, *ng = nil, *ac = nil;
	NSDictionary *rewritten = ACRewriteKeychainDict(attributes, gWantKeychainRelaxAccess, YES, &og, &ng, &ac);
	OSStatus st = ac_orig_SecItemAdd(rewritten ? (__bridge CFDictionaryRef)rewritten : attributes, result);
	ACLogKeychainOp("SecItemAdd", og, ng, ac, st);
	return st;
}

static OSStatus ac_hook_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
	NSString *og = nil, *ng = nil, *ac = nil;
	NSDictionary *rewritten = ACRewriteKeychainDict(query, NO, NO, &og, &ng, &ac);
	OSStatus st = ac_orig_SecItemCopyMatching(rewritten ? (__bridge CFDictionaryRef)rewritten : query, result);
	ACLogKeychainOp("SecItemCopyMatching", og, ng, ac, st);
	return st;
}

static OSStatus ac_hook_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
	NSString *og1 = nil, *ng1 = nil, *ac1 = nil;
	NSString *og2 = nil, *ng2 = nil, *ac2 = nil;
	NSDictionary *rq = ACRewriteKeychainDict(query, NO, NO, &og1, &ng1, &ac1);
	NSDictionary *ru = ACRewriteKeychainDict(attributesToUpdate, gWantKeychainRelaxAccess, NO, &og2, &ng2, &ac2);
	OSStatus st = ac_orig_SecItemUpdate(
		rq ? (__bridge CFDictionaryRef)rq : query,
		ru ? (__bridge CFDictionaryRef)ru : attributesToUpdate
	);
	ACLogKeychainOp("SecItemUpdate", og1 ?: og2, ng1 ?: ng2, ac2 ?: ac1, st);
	return st;
}

static OSStatus ac_hook_SecItemDelete(CFDictionaryRef query) {
	NSString *og = nil, *ng = nil, *ac = nil;
	NSDictionary *rewritten = ACRewriteKeychainDict(query, NO, NO, &og, &ng, &ac);
	OSStatus st = ac_orig_SecItemDelete(rewritten ? (__bridge CFDictionaryRef)rewritten : query);
	ACLogKeychainOp("SecItemDelete", og, ng, ac, st);
	return st;
}

typedef struct {
	const char *name;
	void *hook;
	void **orig;
} ACKeychainRebind;

static ACKeychainRebind gKeychainRebinds[] = {
	{"SecItemAdd", (void *)ac_hook_SecItemAdd, (void **)&ac_orig_SecItemAdd},
	{"SecItemCopyMatching", (void *)ac_hook_SecItemCopyMatching, (void **)&ac_orig_SecItemCopyMatching},
	{"SecItemUpdate", (void *)ac_hook_SecItemUpdate, (void **)&ac_orig_SecItemUpdate},
	{"SecItemDelete", (void *)ac_hook_SecItemDelete, (void **)&ac_orig_SecItemDelete},
};
#define AC_KEYCHAIN_NREBIND (sizeof(gKeychainRebinds) / sizeof(gKeychainRebinds[0]))

static void ACRebindKeychainImage(const struct mach_header *rawMH, intptr_t slide) {
	if (!gWantKeychain || !gKeychainHooked || !rawMH) return;
	if ((const void *)rawMH == gSelfImageHeader) return;
	if (rawMH->magic != MH_MAGIC_64) return;

	pthread_mutex_lock(&gKeychainRebindLock);
	if (!gKeychainReboundImages) {
		gKeychainReboundImages = CFSetCreateMutable(kCFAllocatorDefault, 0, NULL);
	}
	if (CFSetContainsValue(gKeychainReboundImages, rawMH)) {
		pthread_mutex_unlock(&gKeychainRebindLock);
		return;
	}
	CFSetAddValue(gKeychainReboundImages, rawMH);
	pthread_mutex_unlock(&gKeychainRebindLock);

	Dl_info di;
	if (!dladdr(rawMH, &di) || !di.dli_fname) return;
	if (!strstr(di.dli_fname, ".app/")) return;
	if (strstr(di.dli_fname, "CydiaSubstrate") ||
		strstr(di.dli_fname, "ElleKit") ||
		strstr(di.dli_fname, "BeeperMultiForward") ||
		strstr(di.dli_fname, "AssignCompat") ||
		strstr(di.dli_fname, "AssignNotify")) {
		return;
	}

	const struct mach_header_64 *mh = (const struct mach_header_64 *)rawMH;
	if (mh->ncmds > 512 || mh->sizeofcmds > 0x20000) return;
	const uint8_t *p = (const uint8_t *)(mh + 1);
	const uint8_t *end = p + mh->sizeofcmds;
	int hits = 0;

	for (uint32_t c = 0; c < mh->ncmds; c++) {
		const struct load_command *lc = (const struct load_command *)p;
		if (p + sizeof(*lc) > end || lc->cmdsize < sizeof(*lc) || p + lc->cmdsize > end) break;
		if (lc->cmd == LC_SEGMENT_64) {
			const struct segment_command_64 *sg = (const struct segment_command_64 *)lc;
			char segname[17] = {0};
			memcpy(segname, sg->segname, 16);
			BOOL isConst = !strcmp(segname, "__DATA_CONST") || !strcmp(segname, "__AUTH_CONST");
			BOOL isData = isConst || !strcmp(segname, "__DATA") || !strcmp(segname, "__AUTH") || !strcmp(segname, "__DATA_DIRTY");
			if (isData && lc->cmdsize >= sizeof(*sg) + (uint64_t)sg->nsects * sizeof(struct section_64)) {
				const struct section_64 *sec = (const struct section_64 *)(sg + 1);
				for (uint32_t s = 0; s < sg->nsects; s++, sec++) {
					char sectname[17] = {0};
					memcpy(sectname, sec->sectname, 16);
					uint32_t type = sec->flags & SECTION_TYPE;
					BOOL ptrs = type == S_NON_LAZY_SYMBOL_POINTERS || type == S_LAZY_SYMBOL_POINTERS ||
								!strcmp(sectname, "__got") || !strcmp(sectname, "__auth_got") || !strcmp(sectname, "__la_symbol_ptr");
					if (!ptrs) continue;
					if (sec->addr < sg->vmaddr || sec->addr + sec->size > sg->vmaddr + sg->vmsize || (sec->addr & 7) || (sec->size & 7)) continue;
					uintptr_t *slots = (uintptr_t *)(sec->addr + slide);
					size_t n = sec->size / sizeof(uintptr_t);
					for (size_t i = 0; i < n; i++) {
						uintptr_t v = slots[i] & 0x0000007fffffffffULL;
						if (!v) continue;
						for (size_t r = 0; r < AC_KEYCHAIN_NREBIND; r++) {
							void *orig = *gKeychainRebinds[r].orig;
							if (!orig || v != ((uintptr_t)orig & 0x0000007fffffffffULL)) continue;
							vm_address_t page = (vm_address_t)&slots[i] & ~(vm_address_t)(vm_page_size - 1);
							kern_return_t kr = KERN_SUCCESS;
							if (isConst) {
								kr = vm_protect(mach_task_self(), page, vm_page_size, false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
							}
							if (kr != KERN_SUCCESS) break;
							slots[i] = (uintptr_t)gKeychainRebinds[r].hook;
							if (slots[i] == (uintptr_t)gKeychainRebinds[r].hook) hits++;
							if (isConst) {
								vm_protect(mach_task_self(), page, vm_page_size, false, VM_PROT_READ);
							}
							break;
						}
					}
				}
			}
		}
		p += lc->cmdsize;
	}

	if (hits > 0) {
		const char *base = strrchr(di.dli_fname, '/');
		ACKeychainLog(@"rebound %s: %d GOT slot(s)", base ? base + 1 : di.dli_fname, hits);
	}
}

static void ACHookKeychain(void) {
	if (gKeychainHooked) return;
	gKeychainHooked = YES;

	Dl_info me;
	if (dladdr((void *)ACHookKeychain, &me)) gSelfImageHeader = me.dli_fbase;

	void *sec = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
	for (size_t r = 0; r < AC_KEYCHAIN_NREBIND; r++) {
		void *sym = dlsym(RTLD_DEFAULT, gKeychainRebinds[r].name);
		if (!sym && sec) sym = dlsym(sec, gKeychainRebinds[r].name);
		*gKeychainRebinds[r].orig = sym;
	}

	ACLoadKeychainEntitlements();

	uint32_t count = _dyld_image_count();
	for (uint32_t i = 0; i < count; i++) {
		ACRebindKeychainImage(_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i));
	}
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
	if ([shim containsObject:@"keychain"]) {
		gWantKeychain = YES;
		NSNumber *relax = gConfig[@"keychainRelaxAccess"];
		gWantKeychainRelaxAccess = [relax isKindOfClass:[NSNumber class]] ? relax.boolValue : YES;
	}

	NSMutableArray *on = [NSMutableArray array];
	if (gWantSiri) [on addObject:@"siri"];
	if (gWantGroups) [on addObject:@"app-groups"];
	if (gWantPush) [on addObject:@"push"];
	if (gWantCloud) [on addObject:@"icloud"];
	if (gWantKeychain) [on addObject:@"keychain"];
	os_log(ACLog(), "Assign compatibility helper active: %{public}@", on.count ? [on componentsJoinedByString:@", "] : @"nothing");
}

static void ACInstall(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{ ACReadConfig(); });
	if (gWantSiri) ACHookSiri();
	if (gWantGroups) ACHookGroups();
	if (gWantPush) ACHookPush();
	if (gWantCloud) ACHookCloud();
	if (gWantKeychain) ACHookKeychain();
}

static void ACOnImage(const struct mach_header *mh, intptr_t slide) {
	ACInstall();
	if (gWantKeychain) ACRebindKeychainImage(mh, slide);
}

__attribute__((constructor))
static void AssignCompatInit(void) {
	@autoreleasepool {
		ACInstall();
		_dyld_register_func_for_add_image(ACOnImage);
	}
}
