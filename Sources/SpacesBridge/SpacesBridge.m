#import "SpacesBridge.h"
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>

// Only inspect Space topology and identify windows. Movement uses ordinary
// macOS desktop shortcuts with an accessibility-verified title bar.
typedef int (*FCMainConnectionFn)(void);
typedef CFArrayRef (*FCCopyDisplaysFn)(int);
typedef CFArrayRef (*FCCopyWindowSpacesFn)(int, int, CFArrayRef);
typedef AXError (*FCWindowIDFn)(AXUIElementRef, CGWindowID *);
static FCMainConnectionFn mainConnection;
static FCCopyDisplaysFn copyDisplays;
static FCCopyWindowSpacesFn copyWindowSpaces;
static FCWindowIDFn getWindowID;
static void *skyLightHandle;

static void setStatus(int32_t *status, int32_t value) {
    if (status) *status = value;
}

static void initializeBridge(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        skyLightHandle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
                               RTLD_LAZY | RTLD_LOCAL);
        if (!skyLightHandle) return;
        mainConnection = (FCMainConnectionFn)dlsym(skyLightHandle, "SLSMainConnectionID");
        copyDisplays = (FCCopyDisplaysFn)dlsym(skyLightHandle, "SLSCopyManagedDisplaySpaces");
        copyWindowSpaces = (FCCopyWindowSpacesFn)dlsym(skyLightHandle, "SLSCopySpacesForWindows");
        getWindowID = (FCWindowIDFn)dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow");
    });
}

FCSpacesCapabilities fc_spaces_capabilities(void) {
    initializeBridge();
    int32_t readable = mainConnection && copyDisplays && copyWindowSpaces;
    return (FCSpacesCapabilities){ readable, getWindowID != NULL };
}

CFArrayRef fc_spaces_copy_displays(int32_t *status) {
    initializeBridge();
    if (!mainConnection || !copyDisplays) { setStatus(status, FC_SPACES_UNAVAILABLE); return NULL; }
    CFArrayRef raw = copyDisplays(mainConnection());
    if (!raw || CFGetTypeID(raw) != CFArrayGetTypeID()) {
        if (raw) CFRelease(raw);
        setStatus(status, FC_SPACES_INVALID_REPLY); return NULL;
    }
    NSMutableArray *displays = [NSMutableArray array];
    BOOL valid = YES;
    for (id value in (__bridge NSArray *)raw) {
        if (![value isKindOfClass:[NSDictionary class]]) { valid = NO; break; }
        id identifier = value[@"Display Identifier"];
        id spaces = value[@"Spaces"];
        if (![identifier isKindOfClass:[NSString class]] || ![identifier length] ||
            ![spaces isKindOfClass:[NSArray class]]) { valid = NO; break; }
        NSMutableArray *orderedSpaces = [NSMutableArray array];
        for (id entry in spaces) {
            if (![entry isKindOfClass:[NSDictionary class]]) { valid = NO; break; }
            id spaceID = entry[@"ManagedSpaceID"];
            if (!spaceID) spaceID = entry[@"id64"];
            id kind = entry[@"type"];
            if (![spaceID isKindOfClass:[NSNumber class]] || ![spaceID unsignedLongLongValue] ||
                ![kind isKindOfClass:[NSNumber class]]) { valid = NO; break; }
            [orderedSpaces addObject:@{ @"id": @([spaceID unsignedLongLongValue]), @"type": @([kind intValue]) }];
        }
        if (!valid) break;
        NSMutableDictionary *display = [@{ @"display": identifier, @"spaces": orderedSpaces } mutableCopy];
        id current = value[@"Current Space"];
        if ([current isKindOfClass:[NSDictionary class]]) {
            id activeID = current[@"ManagedSpaceID"] ?: current[@"id64"];
            if ([activeID isKindOfClass:[NSNumber class]] && [activeID unsignedLongLongValue]) {
                display[@"active"] = @([activeID unsignedLongLongValue]);
            }
        }
        [displays addObject:display];
    }
    CFRelease(raw);
    if (!valid || !displays.count) { setStatus(status, FC_SPACES_INVALID_REPLY); return NULL; }
    setStatus(status, FC_SPACES_OK);
    return CFArrayCreateCopy(kCFAllocatorDefault, (__bridge CFArrayRef)displays);
}

CFArrayRef fc_spaces_copy_window_spaces(CGWindowID window, int32_t *status) {
    initializeBridge();
    if (!window) { setStatus(status, FC_SPACES_INVALID_WINDOW); return NULL; }
    if (!mainConnection || !copyWindowSpaces) { setStatus(status, FC_SPACES_UNAVAILABLE); return NULL; }
    CFArrayRef raw = copyWindowSpaces(mainConnection(), 0x7, (__bridge CFArrayRef)@[@(window)]);
    if (!raw || CFGetTypeID(raw) != CFArrayGetTypeID()) {
        if (raw) CFRelease(raw);
        setStatus(status, FC_SPACES_INVALID_REPLY); return NULL;
    }
    NSMutableArray *identifiers = [NSMutableArray array];
    BOOL valid = YES;
    for (id value in (__bridge NSArray *)raw) {
        if (![value isKindOfClass:[NSNumber class]] || ![value unsignedLongLongValue]) { valid = NO; break; }
        [identifiers addObject:@([value unsignedLongLongValue])];
    }
    CFRelease(raw);
    if (!valid) { setStatus(status, FC_SPACES_INVALID_REPLY); return NULL; }
    setStatus(status, FC_SPACES_OK);
    return CFArrayCreateCopy(kCFAllocatorDefault, (__bridge CFArrayRef)identifiers);
}

AXError fc_spaces_window_id(AXUIElementRef window, CGWindowID *identifier) {
    initializeBridge();
    if (!window || !identifier) return kAXErrorIllegalArgument;
    *identifier = kCGNullWindowID;
    if (!getWindowID) return kAXErrorNotImplemented;
    return getWindowID(window, identifier);
}

// Window IDs in this API are raw integers in pointer slots, not CFNumbers.
// Unlike a list relative to another on-screen window this includes a window
// on a different Space. Keep the query limited to the original window ID.
int32_t fc_spaces_window_owner(CGWindowID window) {
    if (!window) return 0;
    const void *entry = (const void *)(uintptr_t)window;
    CFArrayRef query = CFArrayCreate(kCFAllocatorDefault, &entry, 1, NULL);
    if (!query) return 0;
    NSArray *rows = CFBridgingRelease(CGWindowListCreateDescriptionFromArray(query));
    CFRelease(query);
    if (rows.count != 1) return 0;
    NSDictionary *row = rows.firstObject;
    if ([row[(__bridge NSString *)kCGWindowNumber] unsignedIntValue] != window ||
        ![row[(__bridge NSString *)kCGWindowLayer] isEqual:@0]) return 0;
    return [row[(__bridge NSString *)kCGWindowOwnerPID] intValue];
}
