#import "SpacesBridge.h"
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <objc/runtime.h>
#include <limits.h>
#include <string.h>

// Private ABI discovery is confined to this bridge. No old CompatID mutation or
// Dock scripting addition is used. These interfaces may disappear on any OS.
typedef int (*FCMainConnectionFn)(void);
typedef CFArrayRef (*FCCopyDisplaysFn)(int);
typedef CFArrayRef (*FCCopyWindowSpacesFn)(int, int, CFArrayRef);
typedef AXError (*FCWindowIDFn)(AXUIElementRef, CGWindowID *);
typedef int64_t (*FCSubmitOperationFn)(void *);

@interface NSObject (FCSpacesOperationInitializer)
- (instancetype)initWithWindows:(NSArray<NSNumber *> *)windows spaceID:(uint64_t)spaceID;
@end

static FCMainConnectionFn mainConnection;
static FCCopyDisplaysFn copyDisplays;
static FCCopyWindowSpacesFn copyWindowSpaces;
static FCWindowIDFn getWindowID;
static FCSubmitOperationFn submitOperation;
static Class moveOperationClass;
static void *skyLightHandle;

static void setStatus(int32_t *status, int32_t value) {
    if (status) *status = value;
}

// Some SkyLight releases keep this function local rather than in the export
// trie. Resolve only the exact named symbol in the already loaded image; check
// every Mach-O/string-table boundary before accessing its contents.
static void *findLocalSymbol(const char *name) {
    for (uint32_t imageIndex = 0; imageIndex < _dyld_image_count(); ++imageIndex) {
        const char *path = _dyld_get_image_name(imageIndex);
        if (!path || !strstr(path, "/SkyLight.framework/") ||
            strcmp(strrchr(path, '/') ?: path, "/SkyLight") != 0) continue;
        const struct mach_header *base = _dyld_get_image_header(imageIndex);
        if (!base || base->magic != MH_MAGIC_64) continue;
        const struct mach_header_64 *header = (const struct mach_header_64 *)base;
        if (header->sizeofcmds > 64 * 1024 * 1024 || header->ncmds > 65536) continue;
        const uint8_t *cursor = (const uint8_t *)(header + 1);
        const uint8_t *commandsEnd = cursor + header->sizeofcmds;
        const struct segment_command_64 *linkedit = NULL;
        const struct symtab_command *symtab = NULL;
        BOOL malformed = NO;
        for (uint32_t commandIndex = 0; commandIndex < header->ncmds; ++commandIndex) {
            if ((size_t)(commandsEnd - cursor) < sizeof(struct load_command)) { malformed = YES; break; }
            const struct load_command *command = (const struct load_command *)cursor;
            if (command->cmdsize < sizeof(*command) || command->cmdsize > (size_t)(commandsEnd - cursor)) {
                malformed = YES; break;
            }
            if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(struct segment_command_64)) {
                const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
                if (strncmp(segment->segname, SEG_LINKEDIT, sizeof(segment->segname)) == 0) linkedit = segment;
            } else if (command->cmd == LC_SYMTAB && command->cmdsize >= sizeof(struct symtab_command)) {
                symtab = (const struct symtab_command *)command;
            }
            cursor += command->cmdsize;
        }
        if (malformed || !linkedit || !symtab || !symtab->strsize || !linkedit->vmsize) continue;
        uint64_t symbolBytes = (uint64_t)symtab->nsyms * sizeof(struct nlist_64);
        uint64_t segmentEnd = linkedit->fileoff + linkedit->filesize;
        if (segmentEnd < linkedit->fileoff || symtab->symoff < linkedit->fileoff ||
            symtab->stroff < linkedit->fileoff || symtab->symoff > segmentEnd ||
            symtab->stroff > segmentEnd || symbolBytes > segmentEnd - symtab->symoff ||
            symtab->strsize > segmentEnd - symtab->stroff) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(imageIndex);
        uintptr_t mappedLinkedit = (uintptr_t)(linkedit->vmaddr + slide);
        const struct nlist_64 *symbols = (const struct nlist_64 *)(mappedLinkedit + symtab->symoff - linkedit->fileoff);
        const char *strings = (const char *)(mappedLinkedit + symtab->stroff - linkedit->fileoff);
        for (uint32_t symbolIndex = 0; symbolIndex < symtab->nsyms; ++symbolIndex) {
            const struct nlist_64 *symbol = &symbols[symbolIndex];
            uint32_t offset = symbol->n_un.n_strx;
            if (!offset || offset >= symtab->strsize || (symbol->n_type & N_STAB) ||
                (symbol->n_type & N_TYPE) != N_SECT || !symbol->n_value) continue;
            const char *candidate = strings + offset;
            if (!memchr(candidate, '\0', symtab->strsize - offset)) continue;
            if (strcmp(candidate, name) == 0) return (void *)(uintptr_t)(symbol->n_value + slide);
        }
    }
    return NULL;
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
        moveOperationClass = NSClassFromString(@"SLSBridgedMoveWindowsToManagedSpaceOperation");
        SEL initializer = @selector(initWithWindows:spaceID:);
        if (!moveOperationClass || ![moveOperationClass instancesRespondToSelector:initializer]) return;
        const char *symbol = "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation";
        submitOperation = (FCSubmitOperationFn)findLocalSymbol(symbol);
    });
}

FCSpacesCapabilities fc_spaces_capabilities(void) {
    initializeBridge();
    int32_t readable = mainConnection && copyDisplays && copyWindowSpaces;
    return (FCSpacesCapabilities){ readable, getWindowID != NULL,
        readable && getWindowID && moveOperationClass && submitOperation };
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
        [displays addObject:@{ @"display": identifier, @"spaces": orderedSpaces }];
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

int32_t fc_spaces_submit_window_move(CGWindowID window, uint64_t expected_source, uint64_t destination) {
    FCSpacesCapabilities capabilities = fc_spaces_capabilities();
    if (!capabilities.can_submit_move) return FC_SPACES_UNAVAILABLE;
    if (!window || !expected_source || !destination) return FC_SPACES_INVALID_WINDOW;
    int32_t status = FC_SPACES_OK;
    CFArrayRef membership = fc_spaces_copy_window_spaces(window, &status);
    if (!membership) return status;
    NSArray *windowSpaces = CFBridgingRelease(membership);
    if (windowSpaces.count != 1) return FC_SPACES_AMBIGUOUS;
    uint64_t source = [windowSpaces.firstObject unsignedLongLongValue];
    if (source != expected_source) return FC_SPACES_AMBIGUOUS;
    CFArrayRef topology = fc_spaces_copy_displays(&status);
    if (!topology) return status;
    NSArray *displays = CFBridgingRelease(topology);
    BOOL sameDisplayDesktops = NO;
    for (NSDictionary *display in displays) {
        BOOL sourceIsDesktop = NO, destinationIsDesktop = NO;
        for (NSDictionary *space in display[@"spaces"]) {
            if ([space[@"type"] intValue] != 0) continue;
            uint64_t sid = [space[@"id"] unsignedLongLongValue];
            sourceIsDesktop |= sid == source;
            destinationIsDesktop |= sid == destination;
        }
        sameDisplayDesktops |= sourceIsDesktop && destinationIsDesktop;
    }
    if (!sameDisplayDesktops) return FC_SPACES_UNSUPPORTED;
    if (source == destination) return FC_SPACES_OK;
    id operation = nil;
    @try {
        operation = [[moveOperationClass alloc] initWithWindows:@[@(window)] spaceID:destination];
        if (!operation) return FC_SPACES_SUBMISSION_FAILED;
        // The private return value has no documented completion semantics.
        // The operation is kept alive for the duration of submission under ARC.
        (void)submitOperation((__bridge void *)operation);
        return FC_SPACES_OK;
    } @catch (__unused NSException *exception) {
        return FC_SPACES_SUBMISSION_FAILED;
    } @finally {
#if !__has_feature(objc_arc)
        [operation release];
#endif
    }
}
