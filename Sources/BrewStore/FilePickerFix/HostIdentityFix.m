
//
//  HostIdentityFix.m
//  BrewStore v1.0.7 — BrewStore's own code (GPL-3.0).
//
//  When an app is re-signed with an explicit provisioning profile while
//  keeping its bundle ID, the signed application-identifier
//  (<TEAMID>.<appID>) disagrees with the bundle ID. UIKit fills the
//  document picker's host identity from the bundle ID, and the picker
//  service checks it against the signed app ID — so the picker opens
//  empty or returns nothing. This rewrites the host identifier to the
//  signed app ID, and only then: a missing entitlement, a wildcard
//  entitlement, or an app ID that already equals the bundle ID all mean
//  "do nothing" (self-gating, like FilePickerFixer — see VENDORED-FROM.txt;
//  this file was written from the published mechanism description, not
//  copied from FilePickerFixer or LiveContainer, both AGPL-3.0).
//
//  The decision rule is specified + host-tested in Swift as
//  BrewPickerIdentity.correctedHostIdentifier (Shared/BrewPickerIdentity.swift);
//  this file implements the same rule. If the two ever disagree, the
//  Swift function + its test are the spec.
//
//  Every lookup is defensive: a class or method that does not exist on
//  this iOS version is skipped, never trapped. The DocumentManager
//  classes may not be loaded at launch, so BRWInstallHostIdentityFix
//  is also called from the picker initialisers (FilePickerFix.m) and
//  simply retries until they appear.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import "FilePickerFix.h"

// SecTask forward declarations: the ipeddle iOS 18.6 SDK ships
// Security.h but not SecTask.h (its #include of SecTask.h is skipped
// in this trimmed SDK), so these public-API declarations are written
// out here. The symbols exist in Security.tbd (verified at build
// time) and in the on-device framework — if they ever disappear, the
// link fails loudly instead of silently skipping the fix.
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

// The signed app ID (application-identifier minus the "<TEAMID>."
// prefix), set only when a real mismatch exists. The bundle ID it
// replaces. Both nil until the fix decides there is a mismatch.
static NSString *BRWCorrectedHostID = nil;
static NSString *BRWBundleID = nil;
static BOOL BRWHostIdentityInstalled = NO;

/// application-identifier minus the team prefix, or nil when there is
/// nothing to fix (no entitlement, no dot, wildcard).
static NSString *BRWSignedAppID(void) {
	SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
	if (!task) return nil;
	CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("application-identifier"), NULL);
	CFRelease(task);
	if (!value || CFGetTypeID(value) != CFStringGetTypeID()) {
		if (value) CFRelease(value);
		return nil;
	}
	NSString *entitlement = (__bridge_transfer NSString *)value;
	NSRange dot = [entitlement rangeOfString:@"."];
	if (dot.location == NSNotFound) return nil;
	NSString *appID = [entitlement substringFromIndex:dot.location + 1];
	if (appID.length == 0 || [appID containsString:@"*"]) return nil;
	return appID;
}

static void (*BRWOriginalSetHostIdentifier)(id, SEL, NSString *);

static void BRWSetHostIdentifier(id self, SEL _cmd, NSString *hostIdentifier) {
	if (BRWCorrectedHostID && hostIdentifier && [hostIdentifier isEqualToString:BRWBundleID]) {
		hostIdentifier = BRWCorrectedHostID;
	}
	BRWOriginalSetHostIdentifier(self, _cmd, hostIdentifier);
}

// The archiver reads _hostIdentifier directly, so a config whose
// setter was patched can still archive the bundle ID. Fix the ivar
// before encoding (same need FilePickerFixer documents).
static Ivar BRWHostIdentifierIvar = NULL;
static void (*BRWOriginalEncodeWithCoder)(id, SEL, id);

static void BRWEncodeWithCoder(id self, SEL _cmd, id coder) {
	if (BRWCorrectedHostID && BRWHostIdentifierIvar) {
		object_setIvar(self, BRWHostIdentifierIvar, BRWCorrectedHostID);
	}
	BRWOriginalEncodeWithCoder(self, _cmd, coder);
}

static id (*BRWOriginalConfigForBundleID)(id, SEL, NSString *);

static id BRWConfigForBundleID(id self, SEL _cmd, NSString *bundleIdentifier) {
	if (BRWCorrectedHostID && bundleIdentifier && [bundleIdentifier isEqualToString:BRWBundleID]) {
		bundleIdentifier = BRWCorrectedHostID;
	}
	return BRWOriginalConfigForBundleID(self, _cmd, bundleIdentifier);
}

static void (*BRWOriginalSetCurrentHostAppIdentifier)(id, SEL, NSString *);

static void BRWSetCurrentHostAppIdentifier(id self, SEL _cmd, NSString *identifier) {
	if (BRWCorrectedHostID && identifier && [identifier isEqualToString:BRWBundleID]) {
		identifier = BRWCorrectedHostID;
	}
	if (BRWOriginalSetCurrentHostAppIdentifier) {
		BRWOriginalSetCurrentHostAppIdentifier(self, _cmd, identifier);
	}
}

void BRWInstallHostIdentityFix(void) {
	if (BRWHostIdentityInstalled) return;
	NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
	if (bundleID.length == 0) return;
	NSString *appID = BRWSignedAppID();
	if (appID.length == 0) {
		// No usable entitlement: nothing to fix, and it will not
		// appear later in this launch. Stop checking.
		BRWHostIdentityInstalled = YES;
		return;
	}
	if ([appID isEqualToString:bundleID]) {
		// Signed app ID already matches the bundle ID: the picker
		// service accepts the bundle ID as-is. Nothing to fix.
		NSLog(@"[BrewFilePickerFix] signed app ID matches bundle ID; host-identity fix not needed");
		BRWHostIdentityInstalled = YES;
		return;
	}
	Class docConfig = NSClassFromString(@"DOCConfiguration");
	if (!docConfig) {
		// DocumentManager not loaded yet (it loads on first picker
		// use). Deliberately NOT marked installed: the picker
		// initialisers call this again, when the classes exist.
		NSLog(@"[BrewFilePickerFix] DOCConfiguration not loaded yet; host-identity fix deferred");
		return;
	}
	BRWBundleID = bundleID;
	BRWCorrectedHostID = appID;

	Method setter = class_getInstanceMethod(docConfig, @selector(setHostIdentifier:));
	if (setter) {
		BRWOriginalSetHostIdentifier = (void *)method_setImplementation(setter, (IMP)BRWSetHostIdentifier);
	}
	BRWHostIdentifierIvar = class_getInstanceVariable(docConfig, "_hostIdentifier");
	Method encoder = class_getInstanceMethod(docConfig, @selector(encodeWithCoder:));
	if (encoder && BRWHostIdentifierIvar) {
		BRWOriginalEncodeWithCoder = (void *)method_setImplementation(encoder, (IMP)BRWEncodeWithCoder);
	}
	Method factory = class_getClassMethod(docConfig, @selector(configurationForOpeningDocumentsOfApplicationWithBundleIdentifier:));
	if (factory) {
		BRWOriginalConfigForBundleID = (void *)method_setImplementation(factory, (IMP)BRWConfigForBundleID);
	}
	Class fiNode = NSClassFromString(@"FINode");
	if (fiNode) {
		Method current = class_getClassMethod(fiNode, @selector(setCurrentHostAppIdentifier:));
		if (current) {
			BRWOriginalSetCurrentHostAppIdentifier = (void *)method_setImplementation(current, (IMP)BRWSetCurrentHostAppIdentifier);
		}
	}
	BRWHostIdentityInstalled = YES;
	NSLog(@"[BrewFilePickerFix] hostIdentifier %@ -> %@", bundleID, appID);
}

void BrewFilePickerFixInstall(void) {
	BRWInstallFilePickerFix();
	BRWInstallHostIdentityFix();
}
