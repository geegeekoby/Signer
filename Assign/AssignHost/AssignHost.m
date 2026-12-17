//
//  Assign (GPL-3.0-or-later).
//  Assign's in-process app host. Written for Assign; the general technique (turn an app's
//  executable into a loadable image, sign it with the host's team, dlopen it and call its
//  entry point) was pioneered by LiveContainer (https://github.com/LiveContainer/LiveContainer,
//  AGPL-3.0). No LiveContainer source is included; see the Acknowledgements screen.
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <stdlib.h>
#include <limits.h>
#include <signal.h>
#include <libgen.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <mach-o/loader.h>
#include <mach-o/fat.h>
#include <mach-o/dyld.h>
#include <libkern/OSByteOrder.h>
#import "AssignHost.h"

static NSString *const kAssignHostPendingLaunch = @"AssignHost.pendingLaunch";
static NSString *const kAssignHostLastError = @"AssignHost.lastError";
static NSBundle *gAssignGuestBundle = nil;

// MARK: - Mach-O patching

static uint32_t sh_round8(uint32_t v) { return (v + 7) & ~7u; }

static int sh_patch_slice(struct mach_header_64 *header, size_t sliceSize, const char *path) {
	if (header->magic != MH_MAGIC_64) return -10;
	if (header->filetype == MH_DYLIB) return 0;
	if (header->filetype != MH_EXECUTE) return -11;

	uint8_t *cmdsStart = (uint8_t *)header + sizeof(struct mach_header_64);
	if (sizeof(struct mach_header_64) + header->sizeofcmds > sliceSize) return -12;

	// App Store binaries are FairPlay-encrypted; iOS can't map them once re-signed, so refuse up front.
	{
		struct load_command *scan = (struct load_command *)cmdsStart;
		for (uint32_t i = 0; i < header->ncmds; i++) {
			if (scan->cmd == LC_ENCRYPTION_INFO_64 && ((struct encryption_info_command_64 *)scan)->cryptid != 0) return -20;
			if (scan->cmd == LC_ENCRYPTION_INFO && ((struct encryption_info_command *)scan)->cryptid != 0) return -20;
			scan = (struct load_command *)((uint8_t *)scan + scan->cmdsize);
		}
	}
	header->filetype = MH_DYLIB;
	header->flags |= MH_NO_REEXPORTED_DYLIBS;
	header->flags &= ~MH_PIE;

	struct load_command *lc = (struct load_command *)cmdsStart;
	uint64_t textOffset = 0;
	bool hasIdDylib = false;
	bool hasCodeSig = false;
	struct dylinker_command *dylinker = NULL;
	for (uint32_t i = 0; i < header->ncmds; i++) {
		if (lc->cmd == LC_SEGMENT_64) {
			struct segment_command_64 *seg = (struct segment_command_64 *)lc;
			if (i == 0 && seg->vmaddr == 0 && strcmp(seg->segname, "__PAGEZERO") == 0) {
				// Map a single page instead of 4 GB so the image fits next to the host.
				seg->vmaddr = 0x100000000ULL - 0x4000;
				seg->vmsize = 0x4000;
			}
			if (strcmp(seg->segname, "__TEXT") == 0) {
				struct section_64 *sect = (struct section_64 *)((uint8_t *)seg + sizeof(struct segment_command_64));
				for (uint32_t j = 0; j < seg->nsects; j++) {
					if (strcmp(sect[j].sectname, "__text") == 0) textOffset = sect[j].offset;
				}
			}
		} else if (lc->cmd == LC_ID_DYLIB) {
			hasIdDylib = true;
		} else if (lc->cmd == LC_CODE_SIGNATURE) {
			hasCodeSig = true;
		} else if (lc->cmd == LC_LOAD_DYLINKER) {
			dylinker = (struct dylinker_command *)lc;
		}
		lc = (struct load_command *)((uint8_t *)lc + lc->cmdsize);
	}
	if (hasIdDylib) return 0;

	const char *name = basename((char *)path);
	uint32_t cmdsize = (uint32_t)sizeof(struct dylib_command) + sh_round8((uint32_t)strlen(name) + 1);
	int64_t freeSpace = (int64_t)textOffset - (int64_t)(sizeof(struct mach_header_64) + header->sizeofcmds);
	if (!hasCodeSig) freeSpace -= 0x10; // leave room for the signer to add LC_CODE_SIGNATURE

	if (textOffset > 0 && freeSpace >= cmdsize) {
		memmove(cmdsStart + cmdsize, cmdsStart, header->sizeofcmds);
		struct dylib_command *dc = (struct dylib_command *)cmdsStart;
		memset(dc, 0, cmdsize);
		dc->cmd = LC_ID_DYLIB;
		dc->cmdsize = cmdsize;
		dc->dylib.name.offset = sizeof(struct dylib_command);
		dc->dylib.timestamp = 2;
		dc->dylib.current_version = 0x10000;
		dc->dylib.compatibility_version = 0x10000;
		memcpy((uint8_t *)dc + sizeof(struct dylib_command), name, strlen(name));
		header->ncmds += 1;
		header->sizeofcmds += cmdsize;
		return 0;
	}
	if (dylinker && dylinker->cmdsize >= sizeof(struct dylib_command) + 8) {
		// Reuse LC_LOAD_DYLINKER's slot (a dylib doesn't need it) for a short LC_ID_DYLIB.
		uint32_t size = dylinker->cmdsize;
		struct dylib_command *dc = (struct dylib_command *)dylinker;
		memset(dc, 0, size);
		dc->cmd = LC_ID_DYLIB;
		dc->cmdsize = size;
		dc->dylib.name.offset = sizeof(struct dylib_command);
		dc->dylib.timestamp = 2;
		dc->dylib.current_version = 0x10000;
		dc->dylib.compatibility_version = 0x10000;
		memcpy((uint8_t *)dc + sizeof(struct dylib_command), "app", 3);
		return 0;
	}
	return -13;
}

int AssignHostPatchExecutable(const char *path) {
	int fd = open(path, O_RDWR);
	if (fd < 0) return -1;
	struct stat st;
	if (fstat(fd, &st) != 0 || st.st_size < (off_t)sizeof(struct mach_header_64)) { close(fd); return -2; }
	void *map = mmap(NULL, (size_t)st.st_size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	close(fd);
	if (map == MAP_FAILED) return -3;

	int result = -4;
	uint32_t magic = *(uint32_t *)map;
	if (magic == FAT_CIGAM || magic == FAT_MAGIC) {
		struct fat_header *fh = (struct fat_header *)map;
		uint32_t n = OSSwapBigToHostInt32(fh->nfat_arch);
		struct fat_arch *archs = (struct fat_arch *)((uint8_t *)map + sizeof(struct fat_header));
		result = -5;
		for (uint32_t i = 0; i < n; i++) {
			if ((cpu_type_t)OSSwapBigToHostInt32((uint32_t)archs[i].cputype) != CPU_TYPE_ARM64) continue;
			uint32_t off = OSSwapBigToHostInt32(archs[i].offset);
			uint32_t size = OSSwapBigToHostInt32(archs[i].size);
			if ((off_t)off + size > st.st_size) continue;
			result = sh_patch_slice((struct mach_header_64 *)((uint8_t *)map + off), size, path);
			if (result != 0) break;
		}
	} else if (magic == MH_MAGIC_64) {
		result = sh_patch_slice((struct mach_header_64 *)map, (size_t)st.st_size, path);
	}
	msync(map, (size_t)st.st_size, MS_SYNC);
	munmap(map, (size_t)st.st_size);
	return result;
}

// MARK: - Relaunch

// Captured before a guest takes over NSBundle.mainBundle and HOME.
static NSString *gAssignHostBundleID = nil;
static NSString *gAssignHostDocs = nil;
static NSString *gAssignGuestID = nil;

static NSString *sh_host_bundle_id(void) {
	if (gAssignHostBundleID.length) return gAssignHostBundleID;
	CFBundleRef main = CFBundleGetMainBundle();
	CFStringRef bid = main ? CFBundleGetIdentifier(main) : NULL;
	return bid ? (__bridge NSString *)bid : NSBundle.mainBundle.bundleIdentifier;
}

// Ends the process at once, so FrontBoard brings Assign straight back for the queued open request
// instead of leaving the user on the Home Screen.
static void sh_die_now(void) {
#if defined(__arm64__)
	// ptrace(PT_DENY_ATTACH): same as LiveContainer does right before it restarts itself.
	__asm__ __volatile__("mov x0, #31\n mov x1, #0\n mov x2, #0\n mov x3, #0\n mov x16, #26\n svc #0x80" ::: "x0", "x1", "x2", "x3", "x16", "memory");
#endif
	kill(getpid(), SIGKILL);
	_exit(0);
}

void AssignHostRelaunch(void) {
	NSString *bid = sh_host_bundle_id();
	Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
	SEL defSel = NSSelectorFromString(@"defaultWorkspace");
	id workspace = (wsClass && [wsClass respondsToSelector:defSel]) ? ((id (*)(id, SEL))objc_msgSend)(wsClass, defSel) : nil;
	Class cfgClass = NSClassFromString(@"_LSOpenConfiguration");
	SEL openCfgSel = NSSelectorFromString(@"openApplicationWithBundleIdentifier:configuration:completionHandler:");
	if (workspace && bid && cfgClass && [workspace respondsToSelector:openCfgSel]) {
		// Ask LaunchServices to open Assign (twice, so one request is still queued once this
		// process is gone), and die as soon as it has accepted the request.
		id config = [(id)[cfgClass alloc] init];
		void (^done)(BOOL, NSError *) = ^(BOOL ok, NSError *error) { sh_die_now(); };
		for (int i = 0; i < 2; i++) {
			((void (*)(id, SEL, id, id, id))objc_msgSend)(workspace, openCfgSel, bid, config, done);
		}
		// Safety net if LaunchServices never calls back.
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ sh_die_now(); });
		return;
	}
	SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
	if (workspace && bid && [workspace respondsToSelector:openSel]) {
		((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, openSel, bid);
		((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, openSel, bid);
	}
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		sh_die_now();
	});
}

// MARK: - assign:// links while a guest app is running

// The running guest owns the UI, so an assign:// link (another Home Screen icon, a notification)
// would reach the guest's own delegate. Catch it, save it for Assign, and restart into Assign.
static BOOL sh_take_assign_url(id value) {
	NSURL *url = [value isKindOfClass:NSURL.class] ? value : ([value isKindOfClass:NSString.class] ? [NSURL URLWithString:value] : nil);
	if (!url || ![url.scheme.lowercaseString isEqualToString:@"assign"]) return NO;
	if ([url.host isEqualToString:@"run"] && gAssignGuestID.length) {
		NSString *rid = nil;
		for (NSURLQueryItem *q in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
			if ([q.name isEqualToString:@"id"]) rid = q.value;
		}
		if (!rid) {
			for (NSString *part in url.pathComponents) { if (![part isEqualToString:@"/"]) { rid = part; break; } }
		}
		if ([rid isEqualToString:gAssignGuestID]) return YES; // That app is the one already open.
	}
	if (gAssignHostDocs.length) {
		NSString *dir = [gAssignHostDocs stringByAppendingPathComponent:@"Assign Apps"];
		[NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
		[url.absoluteString writeToFile:[dir stringByAppendingPathComponent:@".pendingURL"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
	}
	AssignHostRelaunch();
	return YES;
}

typedef void (*sh_scene_actions_imp)(id, SEL, id, NSSet *, id);
static sh_scene_actions_imp sh_orig_scene_actions;
static void sh_scene_actions(id self, SEL _cmd, id scene, NSSet *actions, id context) {
	Class urlActionClass = NSClassFromString(@"UIOpenURLAction");
	SEL urlSel = NSSelectorFromString(@"url");
	if (urlActionClass && [actions isKindOfClass:NSSet.class]) {
		for (id action in actions) {
			if (![action isKindOfClass:urlActionClass] || ![action respondsToSelector:urlSel]) continue;
			id url = ((id (*)(id, SEL))objc_msgSend)(action, urlSel);
			if (sh_take_assign_url(url)) {
				NSMutableSet *rest = [actions mutableCopy];
				[rest removeObject:action];
				if (rest.count == 0) return;
				actions = rest;
				break;
			}
		}
	}
	if (sh_orig_scene_actions) sh_orig_scene_actions(self, _cmd, scene, actions, context);
}

typedef void (*sh_app_url_imp)(id, SEL, id, NSDictionary *, id);
static sh_app_url_imp sh_orig_app_url;
static void sh_app_url(id self, SEL _cmd, id action, NSDictionary *payload, id origin) {
	if ([payload isKindOfClass:NSDictionary.class] && sh_take_assign_url(payload[@"UIApplicationLaunchOptionsURLKey"])) return;
	if (sh_orig_app_url) sh_orig_app_url(self, _cmd, action, payload, origin);
}

static void sh_install_url_hooks(void) {
	Method m = class_getInstanceMethod(NSClassFromString(@"UIScene"), NSSelectorFromString(@"scene:didReceiveActions:fromTransitionContext:"));
	if (m && !sh_orig_scene_actions) {
		sh_orig_scene_actions = (sh_scene_actions_imp)method_getImplementation(m);
		method_setImplementation(m, (IMP)sh_scene_actions);
	}
	Method a = class_getInstanceMethod(NSClassFromString(@"UIApplication"), NSSelectorFromString(@"_applicationOpenURLAction:payload:origin:"));
	if (a && !sh_orig_app_url) {
		sh_orig_app_url = (sh_app_url_imp)method_getImplementation(a);
		method_setImplementation(a, (IMP)sh_app_url);
	}
}

// MARK: - Bootstrap (runs before Assign's own main)

static id sh_mainBundle(id self, SEL _cmd) { return gAssignGuestBundle; }

// Last check before dlopen. The Swift side normally catches these first; this covers a
// pending launch that was queued by an older copy. An encrypted App Store binary and a
// guest signed for a different team both come back from dlopen as "code signature invalid".
static uint32_t sh_le32(const uint8_t *p) {
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint32_t sh_be32(const uint8_t *p) {
	return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static NSString *sh_team_in_blob(const uint8_t *blob, size_t size) {
	if (size < 12 || sh_be32(blob) != 0xfade0cc0) return nil;
	uint32_t count = sh_be32(blob + 8);
	if (count > 64 || size < 12 + (size_t)count * 8) return nil;
	for (uint32_t i = 0; i < count; i++) {
		uint32_t type = sh_be32(blob + 12 + i * 8);
		uint32_t slot = sh_be32(blob + 16 + i * 8);
		if (type != 0 && type != 0x1000) continue;
		if ((size_t)slot + 52 > size || sh_be32(blob + slot) != 0xfade0c02) continue;
		if (sh_be32(blob + slot + 8) < 0x20200) continue;
		uint32_t teamOff = sh_be32(blob + slot + 48);
		if (teamOff < 52 || (size_t)slot + teamOff >= size) continue;
		const char *s = (const char *)(blob + slot + teamOff);
		size_t n = 0;
		while (n < 32 && (size_t)slot + teamOff + n < size && s[n] != 0) n++;
		if (n == 0) continue;
		return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding];
	}
	return nil;
}

static void sh_scan_slice(const uint8_t *base, size_t size, BOOL *encrypted, NSString *__strong *team) {
	if (size < sizeof(struct mach_header_64) || sh_le32(base) != MH_MAGIC_64) return;
	const struct mach_header_64 *header = (const struct mach_header_64 *)base;
	if ((size_t)header->sizeofcmds > size - sizeof(struct mach_header_64)) return;
	const uint8_t *p = base + sizeof(struct mach_header_64);
	const uint8_t *end = p + header->sizeofcmds;
	uint64_t csOff = 0, csSize = 0;
	for (uint32_t i = 0; i < header->ncmds && p + 8 <= end; i++) {
		uint32_t cmd = sh_le32(p);
		uint32_t cmdsize = sh_le32(p + 4);
		if (cmdsize < 8 || p + cmdsize > end) return;
		if (cmd == LC_ENCRYPTION_INFO_64 && cmdsize >= 24 && sh_le32(p + 16) != 0) *encrypted = YES;
		if (cmd == LC_ENCRYPTION_INFO && cmdsize >= 20 && sh_le32(p + 16) != 0) *encrypted = YES;
		if (cmd == LC_CODE_SIGNATURE && cmdsize >= 16) {
			csOff = sh_le32(p + 8);
			csSize = sh_le32(p + 12);
		}
		p += cmdsize;
	}
	if (*team == nil && csSize >= 20 && csOff < size && csSize <= size - csOff) {
		size_t take = (size_t)MIN(csSize, (uint64_t)8192);
		*team = sh_team_in_blob(base + csOff, take);
	}
}

static NSString *sh_block_reason(const char *guestPath) {
	int fd = open(guestPath, O_RDONLY);
	if (fd < 0) return nil;
	struct stat st;
	if (fstat(fd, &st) != 0 || st.st_size < (off_t)sizeof(struct mach_header_64)) { close(fd); return nil; }
	size_t fileSize = (size_t)st.st_size;
	void *map = mmap(NULL, fileSize, PROT_READ, MAP_PRIVATE, fd, 0);
	close(fd);
	if (map == MAP_FAILED) return nil;
	const uint8_t *bytes = map;
	BOOL encrypted = NO;
	NSString *guestTeam = nil;
	uint32_t magic = sh_le32(bytes);
	if (fileSize >= 8 && (sh_be32(bytes) == FAT_MAGIC || sh_be32(bytes) == FAT_CIGAM)) {
		BOOL swap = sh_be32(bytes) == FAT_CIGAM;
		uint32_t n = swap ? sh_le32(bytes + 4) : sh_be32(bytes + 4);
		for (uint32_t i = 0; i < n && i < 8; i++) {
			size_t at = 8 + (size_t)i * 20;
			if (at + 20 > fileSize) break;
			uint32_t cpu = swap ? sh_le32(bytes + at) : sh_be32(bytes + at);
			uint32_t off = swap ? sh_le32(bytes + at + 8) : sh_be32(bytes + at + 8);
			uint32_t sz = swap ? sh_le32(bytes + at + 12) : sh_be32(bytes + at + 12);
			if (n > 1 && cpu != CPU_TYPE_ARM64) continue;
			if ((size_t)off + 32 > fileSize || (size_t)off + sz > fileSize) continue;
			sh_scan_slice(bytes + off, sz, &encrypted, &guestTeam);
		}
	} else if (magic == MH_MAGIC_64) {
		sh_scan_slice(bytes, fileSize, &encrypted, &guestTeam);
	}
	NSString *hostTeam = nil;
	BOOL hostEncrypted = NO;
	const char *hostPath = _dyld_get_image_name(0);
	if (!encrypted && hostPath) {
		int hfd = open(hostPath, O_RDONLY);
		if (hfd >= 0) {
			struct stat hs;
			if (fstat(hfd, &hs) == 0 && hs.st_size > 0) {
				void *hmap = mmap(NULL, (size_t)hs.st_size, PROT_READ, MAP_PRIVATE, hfd, 0);
				if (hmap != MAP_FAILED) {
					sh_scan_slice(hmap, (size_t)hs.st_size, &hostEncrypted, &hostTeam);
					(void)hostEncrypted;
					munmap(hmap, (size_t)hs.st_size);
				}
			}
			close(hfd);
		}
	}
	munmap(map, fileSize);
	if (encrypted) {
		return @"This IPA is encrypted (App Store copy). Apps that run inside Assign need a decrypted IPA.";
	}
	if (hostTeam.length > 0 && (guestTeam.length == 0 || ![guestTeam isEqualToString:hostTeam])) {
		return @"assign-host-certificate: this app is not signed with Assign's team, so iOS won't load it.";
	}
	return nil;
}

static void sh_fail(NSString *message) {
	NSLog(@"[AssignHost] %@", message);
	[NSUserDefaults.standardUserDefaults setObject:message forKey:kAssignHostLastError];
}

static const struct mach_header_64 *sh_find_image(const char *realExec) {
	for (uint32_t i = 0; i < _dyld_image_count(); i++) {
		const char *name = _dyld_get_image_name(i);
		if (!name) continue;
		char resolved[PATH_MAX];
		const char *cmp = realpath(name, resolved) ? resolved : name;
		if (strcmp(cmp, realExec) == 0) return (const struct mach_header_64 *)_dyld_get_image_header(i);
	}
	return NULL;
}


// MARK: - Cloud notifier capture (in-process, runs alongside the guest)

static NSString *sh_ig_sessionid(NSString **dsUserId) {
	NSString *sid = nil;
	for (NSHTTPCookie *c in NSHTTPCookieStorage.sharedHTTPCookieStorage.cookies) {
		if ([c.domain containsString:@"instagram.com"]) {
			if ([c.name isEqualToString:@"sessionid"]) sid = c.value;
			else if ([c.name isEqualToString:@"ds_user_id"] && dsUserId) *dsUserId = c.value;
		}
	}
	return sid;
}

// Posts the captured session to Assign Web. The value is never logged.
static void sh_post_ingest(NSString *base, NSString *token, NSString *bundleId, NSString *sid, NSString *ds) {
	NSURL *url = [NSURL URLWithString:[base stringByAppendingString:@"/api/notify?op=ingest"]];
	if (!url || sid.length == 0) return;
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
	req.HTTPMethod = @"POST";
	[req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
	[req setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
	NSMutableDictionary *body = [@{@"bundleId": bundleId, @"sessionid": sid} mutableCopy];
	if (ds.length) body[@"dsUserId"] = ds;
	req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
	[[NSURLSession.sharedSession dataTaskWithRequest:req] resume];
}

// Posts notifications the guest app itself created. The text is never logged.
static void sh_post_ingest_events(NSString *base, NSString *token, NSString *bundleId, NSArray *events) {
	NSURL *url = [NSURL URLWithString:[base stringByAppendingString:@"/api/notify?op=ingest"]];
	if (!url || events.count == 0) return;
	NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
	req.HTTPMethod = @"POST";
	[req setValue:@"application/json" forHTTPHeaderField:@"content-type"];
	[req setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
	req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"bundleId": bundleId, @"events": events} options:0 error:NULL];
	if (req.HTTPBody) [[NSURLSession.sharedSession dataTaskWithRequest:req] resume];
}

// Cloud for an app other than Instagram: forward notifications the guest posts through iOS.
// Instagram keeps the session capture below. Identifiers Assign itself uses are skipped.
static NSString *shRelayBase, *shRelayToken, *shRelayBundle;
static NSMutableSet<NSString *> *shRelaySent;
static NSObject *shRelayLock;

static NSString *sh_call_str(id obj, SEL sel) {
	if (!obj || ![obj respondsToSelector:sel]) return nil;
	id v = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
	return [v isKindOfClass:NSString.class] ? v : nil;
}

typedef void (*sh_add_req_imp)(id, SEL, id, id);
static sh_add_req_imp sh_orig_add_req;

static void sh_add_req(id self, SEL _cmd, id request, id completion) {
	@autoreleasepool {
		NSString *ident = sh_call_str(request, @selector(identifier));
		if (ident.length == 0 || ![ident hasPrefix:@"Assign."]) {
			id content = (request && [request respondsToSelector:@selector(content)]) ? ((id (*)(id, SEL))objc_msgSend)(request, @selector(content)) : nil;
			NSString *title = [sh_call_str(content, @selector(title)) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
			NSString *body = [sh_call_str(content, @selector(body)) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
			if ((title.length || body.length) && shRelayBase.length && shRelayToken.length && shRelayBundle.length) {
				NSString *key = [NSString stringWithFormat:@"%@\n%@\n%@", ident ?: @"", title ?: @"", body ?: @""];
				BOOL fresh = NO;
				@synchronized (shRelayLock) {
					fresh = ![shRelaySent containsObject:key];
					if (fresh) {
						if (shRelaySent.count > 200) [shRelaySent removeAllObjects];
						[shRelaySent addObject:key];
					}
				}
				if (fresh) {
					NSMutableDictionary *event = [NSMutableDictionary dictionary];
					if (ident.length) event[@"id"] = ident;
					if (title.length) event[@"title"] = title;
					if (body.length) event[@"body"] = body;
					sh_post_ingest_events(shRelayBase, shRelayToken, shRelayBundle, @[event]);
				}
			}
		}
	}
	if (sh_orig_add_req) sh_orig_add_req(self, _cmd, request, completion);
}

static void sh_install_relay(NSString *base, NSString *token, NSString *bundleId) {
	if (!shRelaySent) shRelaySent = [NSMutableSet set];
	if (!shRelayLock) shRelayLock = [NSObject new];
	shRelayBase = base;
	shRelayToken = token;
	shRelayBundle = bundleId;
	dlopen("/System/Library/Frameworks/UserNotifications.framework/UserNotifications", RTLD_LAZY);
	Class cls = NSClassFromString(@"UNUserNotificationCenter");
	Method m = class_getInstanceMethod(cls, @selector(addNotificationRequest:withCompletionHandler:));
	if (!m || sh_orig_add_req) return;
	sh_orig_add_req = (sh_add_req_imp)method_getImplementation(m);
	method_setImplementation(m, (IMP)sh_add_req);
}

static BOOL sh_is_instagram(NSString *bundleId) {
	NSString *b = bundleId.lowercaseString;
	return [b isEqualToString:@"com.burbn.instagram"] || [b hasPrefix:@"com.burbn.instagram."];
}

static void sh_start_capture(NSString *base, NSString *token, NSString *bundleId, NSString *method) {
	if (base.length == 0 || token.length == 0 || bundleId.length == 0) return;
	BOOL cloud = [method isEqualToString:@"cloud"];
	if (!cloud) return; // Local watching is handled on the Swift side; nothing to capture here.
	if (!sh_is_instagram(bundleId)) { sh_install_relay(base, token, bundleId); return; }
	[NSThread detachNewThreadWithBlock:^{
		NSString *last = nil;
		while (1) {
			@autoreleasepool {
				NSString *ds = nil;
				NSString *sid = sh_ig_sessionid(&ds);
				if (sid.length && ![sid isEqualToString:last]) {
					sh_post_ingest(base, token, bundleId, sid, ds);
					last = sid;
				}
			}
			[NSThread sleepForTimeInterval:15.0];
		}
	}];
}

__attribute__((constructor))
static void AssignHostBootstrap(int argc, char **argv, char **envp) {
	@autoreleasepool {
		NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
		NSDictionary *launch = [defaults dictionaryForKey:kAssignHostPendingLaunch];
		if (![launch isKindOfClass:NSDictionary.class]) return;
		// One shot: never loop into a crashing app.
		[defaults removeObjectForKey:kAssignHostPendingLaunch];
		[defaults synchronize];

		NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
		gAssignHostDocs = docs;
		gAssignHostBundleID = sh_host_bundle_id();
		NSString *guestID = launch[@"id"];
		if ([guestID isKindOfClass:NSString.class]) gAssignGuestID = guestID;
		NSString *bundleRel = launch[@"bundle"];
		NSString *dataRel = launch[@"data"];
		if (![bundleRel isKindOfClass:NSString.class] || ![dataRel isKindOfClass:NSString.class]) { sh_fail(@"Invalid launch request."); return; }
		NSString *bundlePath = [docs stringByAppendingPathComponent:bundleRel];
		NSString *dataPath = [docs stringByAppendingPathComponent:dataRel];

		NSBundle *guest = [NSBundle bundleWithPath:bundlePath];
		NSString *exec = guest.executablePath;
		if (!guest || !exec) { sh_fail(@"The app's bundle or executable could not be found."); return; }

		NSFileManager *fm = NSFileManager.defaultManager;
		for (NSString *dir in @[@"Documents", @"Library/Caches", @"Library/Preferences", @"Library/Application Support", @"tmp"]) {
			[fm createDirectoryAtPath:[dataPath stringByAppendingPathComponent:dir] withIntermediateDirectories:YES attributes:nil error:nil];
		}

		char realExec[PATH_MAX];
		if (!realpath(exec.fileSystemRepresentation, realExec)) strlcpy(realExec, exec.fileSystemRepresentation, sizeof(realExec));

		NSString *blocked = sh_block_reason(realExec);
		if (blocked) { sh_fail(blocked); return; }

		void *handle = dlopen(realExec, RTLD_LAZY | RTLD_GLOBAL);
		if (!handle) {
			const char *err = dlerror();
			NSString *raw = [NSString stringWithFormat:@"Couldn't load the app: %s", err ? err : "unknown error"];
			// The team already matched (sh_block_reason), so this is the signature on this copy.
			if (err && strstr(err, "code signature invalid")) raw = [@"assign-guest-signature: iOS rejected the signature on this copy of the app.\n\n" stringByAppendingString:raw];
			NSString *diag = [defaults stringForKey:@"AssignHost.signDiag"];
			if (diag.length) raw = [raw stringByAppendingFormat:@"\n\n%@", diag];
			sh_fail(raw);
			return;
		}
		const struct mach_header_64 *header = sh_find_image(realExec);
		if (!header) { sh_fail(@"Loaded the app but couldn't find its image."); return; }

		uint64_t entryoff = 0;
		const struct load_command *lc = (const struct load_command *)((const uint8_t *)header + sizeof(struct mach_header_64));
		for (uint32_t i = 0; i < header->ncmds; i++) {
			if (lc->cmd == LC_MAIN) entryoff = ((const struct entry_point_command *)lc)->entryoff;
			lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
		}
		if (!entryoff) { sh_fail(@"The app has no entry point."); return; }

		// Point the process at the app: its own home folder and its bundle as the main bundle.
		setenv("HOME", dataPath.fileSystemRepresentation, 1);
		setenv("CFFIXED_USER_HOME", dataPath.fileSystemRepresentation, 1);
		setenv("TMPDIR", [[dataPath stringByAppendingPathComponent:@"tmp"] stringByAppendingString:@"/"].fileSystemRepresentation, 1);
		gAssignGuestBundle = guest;
		Method mb = class_getClassMethod(NSBundle.class, @selector(mainBundle));
		method_setImplementation(mb, (IMP)sh_mainBundle);
		[defaults removeObjectForKey:kAssignHostLastError];

		NSString *nMethod = launch[@"notifyMethod"];
		if ([nMethod isKindOfClass:NSString.class]) {
			sh_start_capture(launch[@"notifyBase"], launch[@"notifyToken"], launch[@"notifyBundleId"], nMethod);
		}

		sh_install_url_hooks();

		int (*appMain)(int, char **) = (int (*)(int, char **))((const uint8_t *)header + entryoff);
		exit(appMain(argc, argv));
	}
}
