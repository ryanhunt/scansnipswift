// Adapted from ryanhunt/phastphotoswift (MIT), Sources/CPhastPhotoDriverKit/client.c at f3f95d9.

#include "CScanSnipDriverKit.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stdio.h>

/// IOUserService entries whose IOUserClass is the driver's class (and IOUserServerName, when given). A driver
/// extension's service is registered as an IOUserService carrying its personality's properties.
static CFMutableDictionaryRef matching(const char *serverName) {
    CFMutableDictionaryRef dict = IOServiceMatching("IOUserService");
    if (!dict) return NULL;
    CFMutableDictionaryRef properties = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                  &kCFTypeDictionaryValueCallBacks);
    if (!properties) { CFRelease(dict); return NULL; }
    CFDictionarySetValue(properties, CFSTR("IOUserClass"), CFSTR(SSUSB_DRIVER_CLASS));
    if (serverName) {
        CFStringRef server = CFStringCreateWithCString(kCFAllocatorDefault, serverName, kCFStringEncodingUTF8);
        if (!server) { CFRelease(properties); CFRelease(dict); return NULL; }
        CFDictionarySetValue(properties, CFSTR("IOUserServerName"), server);
        CFRelease(server);
    }
    CFDictionarySetValue(dict, CFSTR(kIOPropertyMatchKey), properties);
    CFRelease(properties);
    return dict;
}

static io_service_t find_service(const char *serverName) {
    CFMutableDictionaryRef dict = matching(serverName);
    if (!dict) return IO_OBJECT_NULL;
    return IOServiceGetMatchingService(kIOMainPortDefault, dict);  // consumes dict
}

int ssusb_describe_services(const char *serverName, char *out, size_t capacity) {
    if (capacity > 0) out[0] = 0;
    CFMutableDictionaryRef dict = matching(serverName);
    if (!dict) return 0;
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, dict, &iterator) != KERN_SUCCESS) return 0;
    int count = 0;
    size_t used = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        uint64_t entry = 0;
        IORegistryEntryGetRegistryEntryID(service, &entry);
        uint32_t busy = 0;
        IOServiceGetBusyState(service, &busy);
        if (used < capacity) {
            int n = snprintf(out + used, capacity - used, "entry %llu busy %u\n", (unsigned long long)entry, busy);
            if (n > 0) used += (size_t)n;
        }
        count++;
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return count;
}

bool ssusb_driver_present(const char *serverName) {
    io_service_t service = find_service(serverName);
    if (service == IO_OBJECT_NULL) return false;
    IOObjectRelease(service);
    return true;
}

static uint16_t personality_id(io_service_t service, CFStringRef key) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    int result = 0;
    if (value) {
        if (CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberIntType, &result);
        CFRelease(value);
    }
    return result > 0 && result <= UINT16_MAX ? (uint16_t)result : 0;
}

// iPadOS can hide the personality properties from direct reads while still
// allowing the kernel to match them. Match both IDs under the original scope.
static bool add_id(CFMutableDictionaryRef properties, CFStringRef key, int value) {
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &value);
    if (!number) return false;
    CFDictionarySetValue(properties, key, number);
    CFRelease(number);
    return true;
}

// Keep the selected object until IOServiceOpen. Never look it up again by position or model.
static kern_return_t services(const char *serverName, uint64_t wanted, ssusb_visitor_t visit,
                              uint16_t matchVendor, uint16_t matchProduct,
                              io_connect_t *connection, uint16_t *vendor, uint16_t *product) {
    if (connection) *connection = 0;
    CFMutableDictionaryRef dict = matching(serverName);
    if (!dict) return kIOReturnBadArgument;
    if (matchVendor && matchProduct) {
        CFMutableDictionaryRef props = (CFMutableDictionaryRef)CFDictionaryGetValue(dict, CFSTR(kIOPropertyMatchKey));
        if (!add_id(props, CFSTR("idVendor"), matchVendor) || !add_id(props, CFSTR("idProduct"), matchProduct)) {
            CFRelease(dict);
            return kIOReturnNoMemory;
        }
    }
    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, dict, &iterator);
    if (kr != KERN_SUCCESS) return kr;
    // An empty match can return success without an iterator.
    if (!iterator) return visit ? KERN_SUCCESS : kIOReturnNotFound;
    io_service_t selected = IO_OBJECT_NULL, service;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        uint64_t entry = 0;
        kr = IORegistryEntryGetRegistryEntryID(service, &entry);
        if (kr != KERN_SUCCESS || !entry) {
            IOObjectRelease(service);
            kr = kIOReturnNoDevice;
            break;
        }
        if (visit) {
            visit(entry, personality_id(service, CFSTR("idVendor")), personality_id(service, CFSTR("idProduct")));
        } else if (!wanted || wanted == entry) {
            if (selected) {
                IOObjectRelease(service);
                kr = kIOReturnBadArgument;
                break;
            }
            selected = service;
            continue;
        }
        IOObjectRelease(service);
    }
    if (!IOIteratorIsValid(iterator)) kr = kIOReturnNoDevice;
    IOObjectRelease(iterator);
    if (!visit && kr == KERN_SUCCESS) {
        if (!selected) return kIOReturnNotFound;
        if (vendor) *vendor = personality_id(selected, CFSTR("idVendor"));
        if (product) *product = personality_id(selected, CFSTR("idProduct"));
        io_connect_t opened = IO_OBJECT_NULL;
        kr = IOServiceOpen(selected, mach_task_self(), 0, &opened);
        if (kr == KERN_SUCCESS) *connection = opened;
    }
    if (selected) IOObjectRelease(selected);
    return kr;
}

ssusb_return_t ssusb_enumerate(const char *serverName, ssusb_visitor_t visit) {
    if (!visit) return kIOReturnBadArgument;
    return services(serverName, 0, visit, 0, 0, NULL, NULL, NULL);
}

ssusb_return_t ssusb_enumerate_model(const char *serverName, uint16_t vendor, uint16_t product, ssusb_visitor_t visit) {
    if (!visit || !vendor || !product) return kIOReturnBadArgument;
    return services(serverName, 0, visit, vendor, product, NULL, NULL, NULL);
}

ssusb_return_t ssusb_open_entry(const char *serverName, uint64_t entry, ssusb_connection_t *connection, uint16_t *vendor, uint16_t *product) {
    *connection = 0;
    if (!entry) return kIOReturnBadArgument;
    return services(serverName, entry, NULL, 0, 0, connection, vendor, product);
}

ssusb_return_t ssusb_open(const char *serverName, ssusb_connection_t *connection, uint16_t *vendor, uint16_t *product) {
    return services(serverName, 0, NULL, 0, 0, connection, vendor, product);
}

ssusb_return_t ssusb_write(ssusb_connection_t connection, const void *bytes, size_t length, uint32_t timeoutMs) {
    if (length == 0 || length > SSUSB_MAX_TRANSFER) return kIOReturnBadArgument;
    uint64_t input[1] = {timeoutMs};
    return IOConnectCallMethod(connection, kSSUSBSelectorWrite, input, 1, bytes, length, NULL, NULL, NULL, NULL);
}

ssusb_return_t ssusb_read(ssusb_connection_t connection, void *buffer, size_t capacity, uint32_t timeoutMs,
                          size_t *received) {
    *received = 0;
    if (capacity == 0 || capacity > SSUSB_MAX_TRANSFER) return kIOReturnBadArgument;
    uint64_t input[2] = {capacity, timeoutMs};
    uint64_t output[1] = {0};
    uint32_t outputCount = 1;
    size_t structSize = capacity;
    kern_return_t kr = IOConnectCallMethod(connection, kSSUSBSelectorRead, input, 2, NULL, 0, output, &outputCount,
                                           buffer, &structSize);
    if (kr == KERN_SUCCESS) {
        // the scalar is the count (see kSSUSBSelectorRead); never trust it past the buffer
        *received = output[0] > capacity ? capacity : (size_t)output[0];
    }
    return kr;
}

ssusb_return_t ssusb_reset(ssusb_connection_t connection) {
    return IOConnectCallMethod(connection, kSSUSBSelectorReset, NULL, 0, NULL, 0, NULL, NULL, NULL, NULL);
}

void ssusb_close(ssusb_connection_t connection) {
    if (connection != IO_OBJECT_NULL) IOServiceClose(connection);
}
