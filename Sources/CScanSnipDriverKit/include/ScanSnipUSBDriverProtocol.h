// The contract between the ScanSnip USB driver extension (Drivers/ScanSnipUSBDriver) and the app-side client
// (this target). Plain C so the driver's DriverKit C++ and the client include the same file.
//
// Adapted from ryanhunt/phastphotoswift (MIT), Sources/CPhastPhotoDriverKit/include/PhastPhotoUSBProtocol.h at
// f3f95d9, a driver for another scanner that ran on an M1 iPad.

#ifndef ScanSnipUSBDriverProtocol_h
#define ScanSnipUSBDriverProtocol_h

/// The driver's C++ class (IOUserClass in its personality); the client finds the service by it.
#define SSUSB_DRIVER_CLASS "ScanSnipUSBDriver"

/// Largest single transfer. USBScanner reads at most 256 KiB at a time; the rest is headroom.
#define SSUSB_MAX_TRANSFER (1u << 20)

/// ExternalMethod selectors.
enum {
    /// scalar in: [timeoutMs]; struct in: the bytes (one bulk OUT transfer).
    kSSUSBSelectorWrite = 0,
    /// scalar in: [maxLength, timeoutMs]; scalar out: [bytes received]; struct out: the bytes (one bulk IN
    /// transfer). The count is always taken from the scalar: above 4096 bytes the struct is the caller's buffer,
    /// which the USB controller fills directly, and its size is not updated.
    kSSUSBSelectorRead = 1,
    /// Resets the device (like replugging the cable). The driver instance is torn down and matched again, so the
    /// client must close its connection and open a new one.
    kSSUSBSelectorReset = 2,
};

#endif
