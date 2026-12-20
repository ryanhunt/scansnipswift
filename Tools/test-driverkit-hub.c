// Run from the package root with
// clang -fblocks -ISources/CScanSnipDriverKit/include Tools/test-driverkit-hub.c -framework IOKit -framework CoreFoundation -o /tmp/hub && /tmp/hub
// Compile the real client against a deterministic registry. No driver, scanner or privileges required.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <assert.h>
#include <stdio.h>

static uint64_t entries[4] = {100, 200};
static unsigned cursor, opens, last, released;
static bool invalid, unplug, hidden;

static kern_return_t matches(mach_port_t port, CFDictionaryRef dict, io_iterator_t *iterator) {
    CFDictionaryRef props = CFDictionaryGetValue(dict, CFSTR(kIOPropertyMatchKey));
    CFStringRef name = CFDictionaryGetValue(props, CFSTR("IOUserServerName"));
    assert(name && CFDictionaryContainsKey(props, CFSTR("IOUserClass")));
    cursor = CFEqual(name, CFSTR("example.Driver")) ? 0 : 3;
    if (hidden) {
        int vendor = 0, product = 0;
        assert(CFNumberGetValue(CFDictionaryGetValue(props, CFSTR("idVendor")), kCFNumberIntType, &vendor));
        assert(CFNumberGetValue(CFDictionaryGetValue(props, CFSTR("idProduct")), kCFNumberIntType, &product));
        assert(vendor == 0x04C5 && product == 0x159F);
        if (cursor == 0) cursor = 1;
    }
    CFRelease(dict);
    *iterator = 9;
    return KERN_SUCCESS;
}

static io_object_t next(io_iterator_t iterator) { return entries[cursor] ? ++cursor : 0; }
static kern_return_t fakeEntry(io_service_t service, uint64_t *id) { *id = entries[service-1]; return 0; }
static kern_return_t releaseObject(io_object_t object) { if (object != 9) released++; return 0; }
static kern_return_t claim(io_service_t service, mach_port_t task, uint32_t type, io_connect_t *connection) {
    opens++;
    last = service;
    if (unplug) return kIOReturnNoDevice;
    *connection = 42;
    return 0;
}

#define IOServiceGetMatchingServices matches
#define IOIteratorNext next
#define IOIteratorIsValid(iterator) (!invalid)
#define IORegistryEntryGetRegistryEntryID fakeEntry
#define IOObjectRelease releaseObject
#define IOServiceOpen claim
static CFTypeRef property(io_service_t service, CFStringRef key) {
    if (hidden) return NULL;
    int value = CFEqual(key, CFSTR("idVendor")) ? 0x04C5 : (service == 1 ? 0x132B : 0x159F);
    return CFNumberCreate(NULL, kCFNumberIntType, &value);
}
#define IORegistryEntryCreateCFProperty(service, key, allocator, options) property(service, key)
#include "../Sources/CScanSnipDriverKit/client.c"

int main(void) {
    const char *bundle = "example.Driver";
    uint32_t connection = 0;
    uint16_t vendor, product;
    __block unsigned seen = 0;
    assert(!ssusb_enumerate(bundle, ^(uint64_t id, uint16_t vid, uint16_t pid) {
        assert(id == entries[seen]);
        assert(vid == 0x04C5 && pid == (seen == 0 ? 0x132B : 0x159F));
        seen++;
    }));
    assert(seen == 2 && !opens && released == 2);
    assert(ssusb_open(bundle, &connection, &vendor, &product) && !opens && released == 4);
    assert(ssusb_open_entry("other.Driver", 200, &connection, &vendor, &product) && !opens);
    assert(ssusb_open_entry(bundle, 0, &connection, &vendor, &product) && !opens);
    assert(!ssusb_open_entry(bundle, 200, &connection, &vendor, &product) && last == 2 && opens == 1);
    assert(vendor == 0x04C5 && product == 0x159F);
    entries[1] = 0;
    assert(ssusb_open_entry(bundle, 200, &connection, &vendor, &product) && !connection && opens == 1);
    entries[1] = 300;
    assert(ssusb_open_entry(bundle, 200, &connection, &vendor, &product) && opens == 1);
    entries[0] = 300;
    assert(ssusb_open_entry(bundle, 300, &connection, &vendor, &product) && opens == 1);
    entries[0] = 100;
    invalid = true;
    assert(ssusb_open_entry(bundle, 300, &connection, &vendor, &product) && opens == 1);
    invalid = false;
    unplug = true;
    assert(ssusb_open_entry(bundle, 300, &connection, &vendor, &product) && last == 2 && !connection && opens == 2);
    unplug = false;
    assert(!ssusb_open_entry(bundle, 300, &connection, &vendor, &product) && last == 2 && opens == 3);
    entries[1] = 0;
    assert(!ssusb_open(bundle, &connection, &vendor, &product) && last == 1 && opens == 4);
    // iPadOS can filter the personality even when app-side property reads return nothing.
    entries[1] = 300;
    hidden = true;
    seen = 0;
    assert(!ssusb_enumerate_model(bundle, 0x04C5, 0x159F, ^(uint64_t id, uint16_t vendor, uint16_t product) {
        assert(id == 300 && !vendor && !product);
        seen++;
    }));
    assert(seen == 1 && opens == 4);
    puts("DriverKit hub tests passed");
}
