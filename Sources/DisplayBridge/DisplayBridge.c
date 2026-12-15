#include "DisplayBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// The IOAV/DisplayServices entry points are private system interfaces. Resolve
// them at runtime and fail explicitly if absent; no software brightness fallback.
typedef CFDictionaryRef (*CreateDisplayInfo)(uint32_t);
typedef CFTypeRef (*CreateAVService)(CFAllocatorRef, io_service_t);
typedef int32_t (*ReadI2C)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
typedef int32_t (*WriteI2C)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
typedef int32_t (*GetNativeBrightness)(uint32_t, float *);
typedef int32_t (*SetNativeBrightness)(uint32_t, float);

static CreateDisplayInfo create_info;
static CreateAVService create_av;
static ReadI2C read_i2c;
static WriteI2C write_i2c;
static GetNativeBrightness native_get;
static SetNativeBrightness native_set;
static pthread_once_t load_once = PTHREAD_ONCE_INIT;

struct FCDisplayConnection {
    uint32_t display_id;
    CFTypeRef service;
    uint32_t chip_address;
    uint16_t maximum;
    bool native;
    uint64_t next_message_ns;
    uint32_t response_offset;
    bool conservative_reads;
};

static void load_interfaces(void) {
    void *core = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY | RTLD_LOCAL);
    void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
    void *display = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL);
    if (core) create_info = (CreateDisplayInfo)dlsym(core, "CoreDisplay_DisplayCreateInfoDictionary");
    if (io) {
        create_av = (CreateAVService)dlsym(io, "IOAVServiceCreateWithService");
        read_i2c = (ReadI2C)dlsym(io, "IOAVServiceReadI2C");
        write_i2c = (WriteI2C)dlsym(io, "IOAVServiceWriteI2C");
    }
    if (display) {
        native_get = (GetNativeBrightness)dlsym(display, "DisplayServicesGetBrightness");
        native_set = (SetNativeBrightness)dlsym(display, "DisplayServicesSetBrightness");
    }
}

static bool string_property_equals(io_registry_entry_t entry, CFStringRef key, CFStringRef expected) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    bool equal = value && CFGetTypeID(value) == CFStringGetTypeID() && CFEqual(value, expected);
    if (value) CFRelease(value);
    return equal;
}

// The requested display's CoreDisplay location identifies an exact framebuffer.
// Its hardware pipe name (e.g. dispext0) also prefixes the AV endpoint name.
// On Macs using the primary DCP for an external display, the framebuffer
// is disp0 while its AV endpoint is dispextE. This is an exact hardware alias,
// not a physical port/connector label or a fallback to another display.
// Keep namespace and uniqueness checks; determine USB-C/HDMI via port state.
static bool matches_endpoint_name(const char *name, const char *pipe) {
    size_t length = strlen(pipe);
    if (length && strncmp(name, pipe, length) == 0 && name[length] == ':') return true;
    return strcmp(pipe, "disp0") == 0 && strncmp(name, "dispextE:", 9) == 0;
}

// Never match monitor brand, enumeration order, the default display, or a
// best-effort EDID score: ambiguous hardware paths must remain an error.
static bool matches_pipe(io_registry_entry_t proxy, const char *pipe, uint64_t namespace_id) {
    bool pipe_matches = false, namespace_matches = false;
    io_registry_entry_t current = proxy;
    IOObjectRetain(current);
    for (int depth = 0; current && depth < 20; depth++) {
        io_name_t name = {0};
        uint64_t identifier = 0;
        if (IORegistryEntryGetName(current, name) == KERN_SUCCESS &&
            matches_endpoint_name(name, pipe)) pipe_matches = true;
        if (IORegistryEntryGetRegistryEntryID(current, &identifier) == KERN_SUCCESS && identifier == namespace_id)
            namespace_matches = true;
        io_registry_entry_t parent = 0;
        IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent);
        IOObjectRelease(current);
        current = parent;
    }
    if (current) IOObjectRelease(current);
    return pipe_matches && namespace_matches;
}

static int32_t find_service(uint32_t display_id, CFTypeRef *service, uint32_t *chip) {
    *service = NULL;
    CFDictionaryRef info = create_info(display_id);
    if (!info) return FC_DISPLAY_BACKEND_UNAVAILABLE;
    CFTypeRef location = CFDictionaryGetValue(info, CFSTR("IODisplayLocation"));
    if (!location || CFGetTypeID(location) != CFStringGetTypeID()) {
        CFRelease(info);
        return FC_DISPLAY_BACKEND_UNAVAILABLE;
    }
    io_registry_entry_t adapter = IORegistryEntryCopyFromPath(kIOMainPortDefault, location);
    CFRelease(info);
    if (!adapter) return FC_DISPLAY_BACKEND_UNAVAILABLE;
    io_registry_entry_t pipe = 0, hardware_namespace = 0;
    io_name_t pipe_name = {0};
    uint64_t namespace_id = 0;
    bool valid = IORegistryEntryGetParentEntry(adapter, kIOServicePlane, &pipe) == KERN_SUCCESS &&
        IORegistryEntryGetName(pipe, pipe_name) == KERN_SUCCESS &&
        IORegistryEntryGetParentEntry(pipe, kIOServicePlane, &hardware_namespace) == KERN_SUCCESS &&
        IORegistryEntryGetRegistryEntryID(hardware_namespace, &namespace_id) == KERN_SUCCESS;
    IOObjectRelease(adapter);
    if (pipe) IOObjectRelease(pipe);
    if (hardware_namespace) IOObjectRelease(hardware_namespace);
    if (!valid || !pipe_name[0]) return FC_DISPLAY_BACKEND_UNAVAILABLE;

    io_iterator_t iterator = 0;
    kern_return_t result = IOServiceGetMatchingServices(kIOMainPortDefault,
        IOServiceMatching("DCPAVServiceProxy"), &iterator);
    if (result != KERN_SUCCESS) return result;
    io_service_t selected = 0, candidate;
    unsigned matches = 0;
    while ((candidate = IOIteratorNext(iterator))) {
        if (string_property_equals(candidate, CFSTR("Location"), CFSTR("External")) &&
            matches_pipe(candidate, pipe_name, namespace_id)) {
            matches++;
            if (!selected) { selected = candidate; IOObjectRetain(selected); }
        }
        IOObjectRelease(candidate);
    }
    IOObjectRelease(iterator);
    if (matches != 1) {
        if (selected) IOObjectRelease(selected);
        return matches > 1 ? FC_DISPLAY_AMBIGUOUS : FC_DISPLAY_BACKEND_UNAVAILABLE;
    }
    *chip = 0x37;
    io_registry_entry_t provider = 0;
    if (IORegistryEntryGetParentEntry(selected, kIOServicePlane, &provider) == KERN_SUCCESS) {
        if (string_property_equals(provider, CFSTR("EPICProviderClass"), CFSTR("AppleDCPMCDP29XX"))) *chip = 0xB7;
        IOObjectRelease(provider);
    }
    *service = create_av(kCFAllocatorDefault, selected);
    IOObjectRelease(selected);
    return *service ? 0 : FC_DISPLAY_BACKEND_UNAVAILABLE;
}

int32_t fc_display_open(uint32_t display_id, FCDisplayConnection **connection) {
    if (!connection) return FC_DISPLAY_INVALID_VALUE;
    *connection = NULL;
    if (!CGDisplayIsOnline(display_id)) return FC_DISPLAY_DISCONNECTED;
    pthread_once(&load_once, load_interfaces);
    FCDisplayConnection *created = calloc(1, sizeof(*created));
    if (!created) return kIOReturnNoMemory;
    created->display_id = display_id;
    created->native = CGDisplayIsBuiltin(display_id);
    int32_t result = 0;
    if (created->native) {
        if (!native_get || !native_set) result = FC_DISPLAY_BACKEND_UNAVAILABLE;
    } else if (!create_info || !create_av || !read_i2c || !write_i2c) {
        result = FC_DISPLAY_BACKEND_UNAVAILABLE;
    } else {
        result = find_service(display_id, &created->service, &created->chip_address);
    }
    if (result) { fc_display_close(created); return result; }
    *connection = created;
    return 0;
}

void fc_display_close(FCDisplayConnection *connection) {
    if (!connection) return;
    if (connection->service) CFRelease(connection->service);
    free(connection);
}

int fc_display_is_native(const FCDisplayConnection *connection) { return connection && connection->native; }

static int32_t parse_reply(const uint8_t bytes[12], uint16_t *current, uint16_t *maximum) {
    uint8_t checksum = 0x50;
    for (unsigned i = 0; i < 11; i++) checksum ^= bytes[i];
    if (bytes[0] != 0x6E || bytes[1] != 0x88 || bytes[2] != 0x02 ||
        bytes[4] != 0x10 || checksum != 0) return FC_DISPLAY_INVALID_REPLY;
    if (bytes[3] == 0x01) return FC_DISPLAY_UNSUPPORTED;
    if (bytes[3] != 0 || bytes[5] != 0) return FC_DISPLAY_INVALID_REPLY;
    uint16_t upper = (uint16_t)((uint16_t)bytes[6] << 8 | bytes[7]);
    uint16_t value = (uint16_t)((uint16_t)bytes[8] << 8 | bytes[9]);
    if (!upper || value > upper) return FC_DISPLAY_INVALID_REPLY;
    *current = value;
    *maximum = upper;
    return 0;
}

static uint64_t monotonic_nanoseconds(void) {
    struct timespec value;
    clock_gettime(CLOCK_MONOTONIC, &value);
    return (uint64_t)value.tv_sec * 1000000000ULL + (uint64_t)value.tv_nsec;
}

static void wait_for_message_slot(FCDisplayConnection *connection) {
    uint64_t now;
    while ((now = monotonic_nanoseconds()) < connection->next_message_ns) {
        usleep((useconds_t)((connection->next_message_ns - now + 999) / 1000));
    }
}

static int32_t read_ddc(FCDisplayConnection *connection, uint32_t offset, bool conservative,
                        uint16_t *current, uint16_t *maximum) {
    uint8_t request[4] = {0x82, 0x01, 0x10, 0xAC};
    unsigned count = conservative ? 2 : 1;
    for (unsigned i = 0; i < count; i++) {
        wait_for_message_slot(connection);
        int32_t result = write_i2c(connection->service, connection->chip_address, 0x51, request, sizeof(request));
        connection->next_message_ns = monotonic_nanoseconds() + 50000000ULL;
        if (result) return result;
    }
    // DDC/CI 1.1 section 4.3 requires at least 40 ms to prepare a VCP reply.
    // Keep the longer query sequence only for a controller that needs it.
    usleep(conservative ? 50000 : 40000);
    uint8_t response[12] = {0};
    int32_t result = read_i2c(connection->service, connection->chip_address, offset, response, sizeof(response));
    return result ? result : parse_reply(response, current, maximum);
}

int32_t fc_display_read(FCDisplayConnection *connection, uint16_t *current, uint16_t *maximum) {
    if (!connection || !current || !maximum) return FC_DISPLAY_INVALID_VALUE;
    *current = *maximum = 0;
    if (!CGDisplayIsOnline(connection->display_id)) return FC_DISPLAY_DISCONNECTED;
    if (connection->native) {
        float value = 0;
        int32_t result = native_get(connection->display_id, &value);
        if (result) return result;
        if (!isfinite(value) || value < 0 || value > 1) return FC_DISPLAY_INVALID_REPLY;
        *current = (uint16_t)lroundf(value * 10000);
        *maximum = connection->maximum = 10000;
        return 0;
    }
    // One standard query normally suffices. On failure, try the two bounded
    // compatibility sequences and remember the working offset/timing per handle.
    int32_t last_result = read_ddc(connection, connection->response_offset,
        connection->conservative_reads, current, maximum);
    if (last_result == FC_DISPLAY_UNSUPPORTED) return last_result;
    if (last_result == 0) { connection->maximum = *maximum; return 0; }
    for (unsigned attempt = 0; attempt < 2; attempt++) {
        uint32_t offset = attempt == 0 ? 0 : 0x51;
        last_result = read_ddc(connection, offset, true, current, maximum);
        if (last_result == 0) {
            connection->maximum = *maximum;
            connection->response_offset = offset;
            connection->conservative_reads = true;
            return 0;
        }
        if (last_result == FC_DISPLAY_UNSUPPORTED) return last_result;
    }
    return last_result;
}

int32_t fc_display_write(FCDisplayConnection *connection, uint16_t value) {
    if (!connection || !connection->maximum) return FC_DISPLAY_NEEDS_READ;
    if (value > connection->maximum) return FC_DISPLAY_INVALID_VALUE;
    if (!CGDisplayIsOnline(connection->display_id)) return FC_DISPLAY_DISCONNECTED;
    if (connection->native) return native_set(connection->display_id, (float)value / connection->maximum);
    uint8_t request[6] = {0x84, 0x03, 0x10, (uint8_t)(value >> 8), (uint8_t)value, 0};
    uint8_t checksum = 0x6E ^ 0x51;
    for (unsigned i = 0; i < 5; i++) checksum ^= request[i];
    request[5] = checksum;
    wait_for_message_slot(connection);
    int32_t result = write_i2c(connection->service, connection->chip_address, 0x51, request, sizeof(request));
    // Section 4.4: allow the display 50 ms before its next command. Enforce
    // this at the transport boundary so the caller need not add another sleep.
    connection->next_message_ns = monotonic_nanoseconds() + 50000000ULL;
    return result;
}
