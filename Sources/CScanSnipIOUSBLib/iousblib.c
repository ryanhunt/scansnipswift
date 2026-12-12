// Written for scansnipswift from Apple's IOUSBLib.h documentation; no code from elsewhere.

#include "CScanSnipIOUSBLib.h"

#include <TargetConditionals.h>

#if TARGET_OS_OSX

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <stdlib.h>

typedef IOUSBInterfaceInterface300 **InterfaceRef;

struct ssiousblib_interface {
    InterfaceRef interface;
    /// Pipe references (1 to GetNumEndpoints), not endpoint addresses.
    UInt8 bulkInPipe;
    UInt8 bulkOutPipe;
    UInt8 bulkInAddress;
    UInt8 bulkOutAddress;
};

ssiousblib_return_t ssiousblib_open(uint32_t service, ssiousblib_interface **result, ssiousblib_step *failedStep) {
    *result = NULL;
    *failedStep = SSIOUSBLIB_STEP_NONE;

    IOCFPlugInInterface **plugIn = NULL;
    SInt32 score = 0;
    IOReturn code = IOCreatePlugInInterfaceForService(service, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID,
                                                      &plugIn, &score);
    if (code != kIOReturnSuccess || plugIn == NULL) {
        *failedStep = SSIOUSBLIB_STEP_PLUGIN;
        return code != kIOReturnSuccess ? code : kIOReturnError;
    }
    InterfaceRef interface = NULL;
    HRESULT queried = (*plugIn)->QueryInterface(plugIn, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID300),
                                                (LPVOID *)&interface);
    IODestroyPlugInInterface(plugIn);
    if (queried != S_OK || interface == NULL) {
        *failedStep = SSIOUSBLIB_STEP_INTERFACE;
        return kIOReturnUnsupported;
    }

    code = (*interface)->USBInterfaceOpen(interface);
    if (code != kIOReturnSuccess) {
        (*interface)->Release(interface);
        *failedStep = SSIOUSBLIB_STEP_OPEN;
        return code;
    }

    ssiousblib_interface *opened = calloc(1, sizeof(ssiousblib_interface));
    if (opened == NULL) {
        (*interface)->USBInterfaceClose(interface);
        (*interface)->Release(interface);
        *failedStep = SSIOUSBLIB_STEP_NONE;
        return kIOReturnNoMemory;
    }
    opened->interface = interface;

    UInt8 count = 0;
    (*interface)->GetNumEndpoints(interface, &count);
    for (UInt8 pipe = 1; pipe <= count; pipe++) {
        UInt8 direction = 0, number = 0, type = 0, interval = 0;
        UInt16 packetSize = 0;
        if ((*interface)->GetPipeProperties(interface, pipe, &direction, &number, &type, &packetSize, &interval)
            != kIOReturnSuccess || type != kUSBBulk) continue;
        if (direction == kUSBIn && opened->bulkInPipe == 0) {
            opened->bulkInPipe = pipe;
            opened->bulkInAddress = 0x80 | number;
        } else if (direction == kUSBOut && opened->bulkOutPipe == 0) {
            opened->bulkOutPipe = pipe;
            opened->bulkOutAddress = number;
        }
    }
    if (opened->bulkInPipe == 0 || opened->bulkOutPipe == 0) {
        ssiousblib_close(opened);
        *failedStep = SSIOUSBLIB_STEP_ENDPOINTS;
        return kIOReturnNotFound;
    }

    // Clear any halt a process that stopped mid-command left on an endpoint, as the IOUSBHost channel does.
    (*interface)->ClearPipeStallBothEnds(interface, opened->bulkOutPipe);
    (*interface)->ClearPipeStallBothEnds(interface, opened->bulkInPipe);
    *result = opened;
    return kIOReturnSuccess;
}

ssiousblib_return_t ssiousblib_write(ssiousblib_interface *opened, const void *bytes, size_t length,
                                     uint32_t timeoutMs) {
    if (length > UINT32_MAX) return kIOReturnBadArgument;
    // WritePipeTO takes a non-const buffer but only reads it.
    return (*opened->interface)->WritePipeTO(opened->interface, opened->bulkOutPipe, (void *)bytes, (UInt32)length,
                                             timeoutMs, timeoutMs);
}

ssiousblib_return_t ssiousblib_read(ssiousblib_interface *opened, void *buffer, size_t capacity, uint32_t timeoutMs,
                                    size_t *received) {
    *received = 0;
    if (capacity > UINT32_MAX) return kIOReturnBadArgument;
    UInt32 size = (UInt32)capacity;
    IOReturn code = (*opened->interface)->ReadPipeTO(opened->interface, opened->bulkInPipe, buffer, &size, timeoutMs,
                                                     timeoutMs);
    // On failure the size is not updated and the buffer holds nothing valid (IOUSBLib.h).
    if (code == kIOReturnSuccess) *received = size;
    return code;
}

ssiousblib_return_t ssiousblib_clear_stall(ssiousblib_interface *opened, bool bulkIn) {
    return (*opened->interface)->ClearPipeStallBothEnds(opened->interface,
                                                        bulkIn ? opened->bulkInPipe : opened->bulkOutPipe);
}

void ssiousblib_endpoints(const ssiousblib_interface *opened, uint8_t *bulkIn, uint8_t *bulkOut) {
    *bulkIn = opened->bulkInAddress;
    *bulkOut = opened->bulkOutAddress;
}

void ssiousblib_close(ssiousblib_interface *opened) {
    if (opened == NULL) return;
    (*opened->interface)->USBInterfaceClose(opened->interface);
    (*opened->interface)->Release(opened->interface);
    free(opened);
}

#endif
