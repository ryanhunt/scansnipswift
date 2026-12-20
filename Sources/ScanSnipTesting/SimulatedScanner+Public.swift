import ScanSnipProtocol
import ScanSnipScanner

extension SimulatedScanner {
    /// The transport to this scanner: pass it to `ScannerDiscovery.find(using:)` and `WiFiScanner`.
    public nonisolated var transport: any VENSTransport { SimulatedTransport(scanner: self) }

    /// The Scan button, as the client then reads it: the button notice (`0x01`) to the registered client's
    /// notification port, with hardware status byte 4 at `21` for a hold (let go after the light flashed) or `01`
    /// for a press. Nothing arrives unless a client is registered with a notification port (standing by).
    public func pressScanButton(held: Bool = false) {
        setButtonByte(held ? 0x21 : 0x01)
        sendNotice(0x01)
    }

    /// The scanner turned off and on again (lid closed, then opened): its registration is gone, and the lid-opened
    /// notice (`0x21`) goes to `VENS.startupNoticePort`, never to the client's notification port. A client that
    /// does not listen there (`standby(listensForStartupNotice: false)`) hears nothing.
    public func openLid() {
        powerCycle()
        sendNotice(0x21)
    }
}
