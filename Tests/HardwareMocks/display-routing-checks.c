// All registry enumeration and AV creation are replaced. No actual display is
// opened and no I2C message is sent by this standalone regression executable.
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOKit/IOKitLib.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static kern_return_t mock_name(io_registry_entry_t, io_name_t);
static kern_return_t mock_id(io_registry_entry_t, uint64_t *);
static kern_return_t mock_parent(io_registry_entry_t, const io_name_t, io_registry_entry_t *);
static kern_return_t mock_retain(io_object_t);
static kern_return_t mock_release(io_object_t);
static CFTypeRef mock_property(io_registry_entry_t, CFStringRef, CFAllocatorRef, IOOptionBits);
static io_registry_entry_t mock_path(mach_port_t, CFStringRef);
static kern_return_t mock_services(mach_port_t, CFDictionaryRef, io_iterator_t *);
static io_object_t mock_next(io_iterator_t);
#define IORegistryEntryGetName mock_name
#define IORegistryEntryGetRegistryEntryID mock_id
#define IORegistryEntryGetParentEntry mock_parent
#define IOObjectRetain mock_retain
#define IOObjectRelease mock_release
#define IORegistryEntryCreateCFProperty mock_property
#define IORegistryEntryCopyFromPath mock_path
#define IOServiceGetMatchingServices mock_services
#define IOIteratorNext mock_next
#include "../../Sources/DisplayBridge/DisplayBridge.c"

typedef struct {
    const char *name, *location, *provider;
    unsigned parent, refs;
    uint64_t id;
    bool bad_name, bad_id;
} Node;
static Node nodes[64];
static unsigned node_count, endpoints[8], endpoint_count, cursor, iterator_refs;
static unsigned checks, create_calls, selected_proxy, framebuffer;
static bool no_info, no_location, bad_location, no_adapter, fail_av, fail_services;

static void check(bool condition, const char *message) {
    checks++;
    if (!condition) { fprintf(stderr, "Display routing FAILED: %s\n", message); exit(1); }
}
static unsigned add(const char *name, unsigned parent, uint64_t id) {
    unsigned index = ++node_count;
    nodes[index] = (Node){.name=name, .parent=parent, .id=id};
    return index;
}
static unsigned endpoint(const char *name, unsigned space, const char *location, bool hdmi) {
    unsigned provider = add(name, space, 1000 + node_count);
    nodes[provider].provider = hdmi ? "AppleDCPMCDP29XX" : "AppleDCPDPTX";
    unsigned proxy = add("DCPAVServiceProxy", provider, 2000 + node_count);
    nodes[proxy].location = location;
    endpoints[endpoint_count++] = proxy;
    return proxy;
}
static void reset(const char *pipe) {
    memset(nodes, 0, sizeof(nodes)); node_count=endpoint_count=cursor=iterator_refs=0;
    create_calls=selected_proxy=0;
    no_info=no_location=bad_location=no_adapter=fail_av=fail_services=false;
    unsigned space = add("hardware", 0, 100);
    unsigned device = add(pipe, space, 101);
    framebuffer = add("AppleCLCD2", device, 102);
}
static kern_return_t mock_retain(io_object_t entry) {
    if (entry == 999) iterator_refs++; else nodes[entry].refs++;
    return 0;
}
static kern_return_t mock_release(io_object_t entry) {
    unsigned *refs = entry == 999 ? &iterator_refs : &nodes[entry].refs;
    if (!entry || !*refs) { fputs("Unbalanced registry release\n", stderr); exit(1); }
    (*refs)--; return 0;
}
static kern_return_t mock_name(io_registry_entry_t entry, io_name_t output) {
    if (nodes[entry].bad_name) return kIOReturnError;
    snprintf(output, sizeof(io_name_t), "%s", nodes[entry].name); return 0;
}
static kern_return_t mock_id(io_registry_entry_t entry, uint64_t *output) {
    if (nodes[entry].bad_id) return kIOReturnError;
    *output=nodes[entry].id; return 0;
}
static kern_return_t mock_parent(io_registry_entry_t entry, const io_name_t plane, io_registry_entry_t *output) {
    (void)plane; *output=nodes[entry].parent;
    if (!*output) return kIOReturnNotFound;
    mock_retain(*output); return 0;
}
static CFTypeRef mock_property(io_registry_entry_t entry, CFStringRef key, CFAllocatorRef allocator, IOOptionBits options) {
    (void)allocator; (void)options;
    const char *value = CFEqual(key, CFSTR("Location")) ? nodes[entry].location : nodes[entry].provider;
    return value ? CFStringCreateWithCString(NULL, value, kCFStringEncodingUTF8) : NULL;
}
static io_registry_entry_t mock_path(mach_port_t port, CFStringRef path) {
    (void)port; (void)path;
    if (no_adapter) return 0;
    mock_retain(framebuffer); return framebuffer;
}
static kern_return_t mock_services(mach_port_t port, CFDictionaryRef match, io_iterator_t *iterator) {
    (void)port; if (match) CFRelease(match);
    if (fail_services) return kIOReturnError;
    cursor=0; *iterator=999; mock_retain(999); return 0;
}
static io_object_t mock_next(io_iterator_t iterator) {
    (void)iterator;
    if (cursor == endpoint_count) return 0;
    unsigned proxy=endpoints[cursor++]; mock_retain(proxy); return proxy;
}
static CFDictionaryRef mock_info(uint32_t display_id) {
    (void)display_id;
    if (no_info) return NULL;
    CFMutableDictionaryRef info=CFDictionaryCreateMutable(NULL,0,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    if (!no_location) CFDictionarySetValue(info, CFSTR("IODisplayLocation"), bad_location ? (CFTypeRef)kCFBooleanTrue : CFSTR("mock/framebuffer"));
    return info;
}
static CFTypeRef mock_av(CFAllocatorRef allocator, io_service_t proxy) {
    (void)allocator; create_calls++; selected_proxy=proxy;
    return fail_av ? NULL : CFStringCreateWithCString(NULL,"mock AV",kCFStringEncodingUTF8);
}
static void expect(int32_t expected, unsigned proxy, uint32_t address) {
    create_info=mock_info; create_av=mock_av;
    CFTypeRef service=NULL; uint32_t chip=0;
    int32_t result=find_service(2,&service,&chip);
    check(result==expected,"exact capability/error result");
    check(expected ? service==NULL && create_calls<=1 : service!=NULL && create_calls==1 && selected_proxy==proxy && chip==address,
          "only one verified endpoint is opened with the correct transport address");
    if (service) CFRelease(service);
    bool balanced=iterator_refs==0;
    for (unsigned i=1;i<=node_count;i++) balanced=balanced && nodes[i].refs==0;
    check(balanced,"every success/failure path releases all registry handles");
}
int main(void) {
    reset("disp0");
    unsigned hdmi=endpoint("dispextE:dcpav-service-epic:0",1,"External",true);
    endpoint("dispext0:dcpav-service-epic:0",1,"External",false);
    expect(0,hdmi,0xb7);

    reset("dispext0");
    endpoint("dispextE:dcpav-service-epic:0",1,"External",true);
    unsigned dp=endpoint("dispext0:dcpav-service-epic:0",1,"External",false);
    expect(0,dp,0x37);

    reset("disp0"); endpoint("disp0:dcpav-service-epic:0",1,"External",false); expect(0,endpoints[0],0x37);
    reset("disp1"); endpoint("dispextE:dcpav-service-epic:0",1,"External",true); expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("dispext0"); endpoint("dispext00:dcpav-service-epic:0",1,"External",false); expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); endpoint("dispextExtra:dcpav-service-epic:0",1,"External",true); expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); endpoint("dispextE",1,"External",true); expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); unsigned other=add("other hardware",0,500); endpoint("dispextE:dcpav-service-epic:0",other,"External",true); expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); endpoint("dispextE:dcpav-service-epic:0",1,"Embedded",true); expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); endpoint("dispextE:dcpav-service-epic:0",1,NULL,true); expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); endpoint("dispextE:dcpav-service-epic:0",1,"External",true); endpoint("dispextE:dcpav-service-epic:1",1,"External",true); expect(FC_DISPLAY_AMBIGUOUS,0,0);
    reset("disp0"); endpoint("disp0:dcpav-service-epic:0",1,"External",false); endpoint("dispextE:dcpav-service-epic:0",1,"External",true); expect(FC_DISPLAY_AMBIGUOUS,0,0);
    reset("disp0"); expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); no_info=true; expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); no_location=true; expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); bad_location=true; expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); no_adapter=true; expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); nodes[2].bad_name=true; expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); nodes[1].bad_id=true; expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); nodes[2].parent=0; expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    reset("disp0"); fail_services=true; expect(kIOReturnError,0,0);
    reset("disp0"); endpoint("dispextE:dcpav-service-epic:0",1,"External",true); fail_av=true; expect(FC_DISPLAY_BACKEND_UNAVAILABLE,0,0);
    printf("Display routing checks passed (%u assertions). No hardware accessed.\n",checks);
    return 0;
}
