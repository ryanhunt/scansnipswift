// macOS only: a ScanSnap's USB interface through IOKit's IOUSBLib plug-in (IOUSBInterfaceInterface300), the route
// the App Sandbox allows. IOUSBHost.framework's IOUSBHostInterface is refused there even with
// com.apple.security.device.usb (IOServiceOpen 0xE00002E2, kIOReturnNotPermitted; macOS 27.2, 2026-12-12), and
// IOUSBLib's interface is COM-style C that Swift cannot call cleanly, so this thin layer stands between them.
// Every call blocks; the Swift channel makes them one at a time on its own queue.

#ifndef CScanSnipIOUSBLib_h
#define CScanSnipIOUSBLib_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// IOKit's IOReturn, without pulling IOKit into Swift.
typedef int32_t ssiousblib_return_t;

/// An open interface with its bulk pipes. Opaque.
typedef struct ssiousblib_interface ssiousblib_interface;

/// The step of `ssiousblib_open` that failed, for the error message.
typedef enum {
    /// No step failed, or memory ran out.
    SSIOUSBLIB_STEP_NONE = 0,
    /// IOCreatePlugInInterfaceForService with kIOUSBInterfaceUserClientTypeID.
    SSIOUSBLIB_STEP_PLUGIN = 1,
    /// QueryInterface for IOUSBInterfaceInterface300.
    SSIOUSBLIB_STEP_INTERFACE = 2,
    /// USBInterfaceOpen: another process holds the interface, or the process may not open it.
    SSIOUSBLIB_STEP_OPEN = 3,
    /// No bulk IN and bulk OUT pipe on the interface.
    SSIOUSBLIB_STEP_ENDPOINTS = 4,
} ssiousblib_step;

/// Opens `service` (an IOUSBHostInterface's io_service_t; the caller keeps and releases its own reference), finds
/// its first bulk IN and bulk OUT pipes, and clears any halt left on them. On failure `failedStep` says where and
/// nothing stays open.
ssiousblib_return_t ssiousblib_open(uint32_t service, ssiousblib_interface **interface, ssiousblib_step *failedStep);

/// One bulk OUT transfer of `length` bytes (at most 4 GiB - 1).
ssiousblib_return_t ssiousblib_write(ssiousblib_interface *interface, const void *bytes, size_t length,
                                     uint32_t timeoutMs);

/// One bulk IN transfer of up to `capacity` bytes into `buffer`; `received` gets the count, 0 on failure.
ssiousblib_return_t ssiousblib_read(ssiousblib_interface *interface, void *buffer, size_t capacity, uint32_t timeoutMs,
                                    size_t *received);

/// Clears a halt on the bulk IN pipe (`bulkIn`) or the bulk OUT pipe, on both the host and the device, which also
/// resets the data toggle after a timed-out transfer.
ssiousblib_return_t ssiousblib_clear_stall(ssiousblib_interface *interface, bool bulkIn);

/// The bulk pipes' endpoint addresses (bit 7 set for IN), for diagnosis.
void ssiousblib_endpoints(const ssiousblib_interface *interface, uint8_t *bulkIn, uint8_t *bulkOut);

/// Closes the interface and frees `interface`. Call once.
void ssiousblib_close(ssiousblib_interface *interface);

#ifdef __cplusplus
}
#endif

#endif /* CScanSnipIOUSBLib_h */
