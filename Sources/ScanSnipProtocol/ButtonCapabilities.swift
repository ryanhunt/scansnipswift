extension ScanSnapModel {
    public enum ScanTransport: Sendable, CaseIterable {
        case usb, vens, ssnr, ix2500HTTPS
    }

    /// Evidence for this particular operation. Unsupported means the package offers no such path.
    public enum ScanSupport: Sendable {
        case verified, experimental, unsupported
    }

    public struct ButtonCapabilities: Sendable, Equatable {
        public let directScan: ScanSupport
        public let physicalButton: ScanSupport
        public let temporaryMobileScreen: ScanSupport
        public let savedPanelUser: ScanSupport
    }

    /// USB on iPad requires an M-series iPad and the driver. Verification is model and transport
    /// specific, and may be from a Mac. See docs/BUTTONS.md for the platforms tested.
    public func buttonCapabilities(over transport: ScanTransport) -> ButtonCapabilities {
        let none = ButtonCapabilities(directScan: .unsupported, physicalButton: .unsupported,
                                      temporaryMobileScreen: .unsupported, savedPanelUser: .unsupported)
        let direct: ScanSupport = [.iX100, .iX500, .iX1500].contains(self) ? .verified : .experimental
        switch transport {
        case .usb where supportsUSB:
            let panel = self == .iX1500 || self == .iX1600
            let physical: ScanSupport = touchPanel ? .unsupported : self == .iX500 ? .verified : .experimental
            return .init(directScan: direct, physicalButton: physical, temporaryMobileScreen: .unsupported,
                         savedPanelUser: panel ? direct : .unsupported)
        case .vens where [.iX100, .iX110, .iX500].contains(self):
            return .init(directScan: direct, physicalButton: direct, temporaryMobileScreen: .unsupported,
                         savedPanelUser: .unsupported)
        case .ssnr where self == .iX1500 || self == .iX1600:
            return .init(directScan: direct, physicalButton: .unsupported, temporaryMobileScreen: direct,
                         savedPanelUser: direct)
        case .ix2500HTTPS where self == .iX2500:
            return .init(directScan: .experimental, physicalButton: .unsupported,
                         temporaryMobileScreen: .unsupported, savedPanelUser: .unsupported)
        default:
            return none
        }
    }
}
