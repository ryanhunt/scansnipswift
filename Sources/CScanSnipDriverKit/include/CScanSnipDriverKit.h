// App-side client for the ScanSnip USB driver extension: finds the driver's service in the I/O Registry and calls
// its user client. The iOS SDK has IOKit's C headers but no Swift module, so this thin C layer stands between
// Swift and IOKitLib. It builds on macOS too, where the package uses IOUSBHost instead.

#ifndef CScanSnipDriverKit_h
#define CScanSnipDriverKit_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "ScanSnipUSBDriverProtocol.h"

#ifdef __cplusplus
extern "C" {
#endif

/// IOKit's kern_return_t, without pulling IOKit into Swift.
typedef int32_t ssusb_return_t;
/// io_connect_t; 0 = none.
typedef uint32_t ssusb_connection_t;

/// Whether the driver's service is registered (the driver is enabled and a scanner is attached).
/// `serverName` (the driver's bundle identifier, IOUserServerName) narrows the match; NULL matches any driver of
/// class SSUSB_DRIVER_CLASS.
bool ssusb_driver_present(const char *serverName);

/// For diagnosis: one line per registered driver service ("entry <registry entry ID> busy <n>"), written into `out`
/// (NUL-terminated, truncated to `capacity`). A new entry ID means the scanner re-enumerated. Returns the count.
int ssusb_describe_services(const char *serverName, char *out, size_t capacity);

/// Synchronous snapshot. Zero USB IDs mean unavailable.
typedef void (^ssusb_visitor_t)(uint64_t entry, uint16_t vendor, uint16_t product);
ssusb_return_t ssusb_enumerate(const char *serverName, ssusb_visitor_t visit);

/// Filter by the driver's personality when iPadOS hides registry properties.
ssusb_return_t ssusb_enumerate_model(const char *serverName, uint16_t vendor, uint16_t product, ssusb_visitor_t visit);

/// Only the exact live registry entry may be opened. Zero is invalid.
ssusb_return_t ssusb_open_entry(const char *serverName, uint64_t entry, ssusb_connection_t *connection, uint16_t *vendor, uint16_t *product);

/// Opens only when exactly one service matches.
ssusb_return_t ssusb_open(const char *serverName, ssusb_connection_t *connection, uint16_t *vendor, uint16_t *product);

/// One bulk OUT transfer of `length` bytes.
ssusb_return_t ssusb_write(ssusb_connection_t connection, const void *bytes, size_t length, uint32_t timeoutMs);

/// One bulk IN transfer of up to `capacity` bytes into `buffer`; `received` gets the count.
ssusb_return_t ssusb_read(ssusb_connection_t connection, void *buffer, size_t capacity, uint32_t timeoutMs,
                          size_t *received);

/// Resets the device. The connection is dead afterwards: close it.
ssusb_return_t ssusb_reset(ssusb_connection_t connection);

void ssusb_close(ssusb_connection_t connection);

#ifdef __cplusplus
}
#endif

#endif
