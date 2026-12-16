import Foundation

/// Experimental web API from ScanSnap Home 4.2.0 (SSNetworkComFrwk and SSDevCtlIris) and iX2500
/// firmware 0V00 (libweb_api and the dummy inquiry fixture). Not yet checked on hardware.
public enum IX2500 {
    public enum Read: String, Sendable {
        case info = "/api/v2/device-info?inquiry=raw&eep=parsed"
        case hardwareStatus = "/api/v2/device-info/hardware-status?operation_code=1"
    }

    public struct Info: Sendable, Equatable {
        public let inquiry: VENS.Inquiry
        public let pages: UInt32?
        public let pickRoller: UInt32?
        public let brakeRoller: UInt32?

        /// Keep only INQUIRY and counts. The response may also contain a serial number and settings.
        public init?(data: Data) {
            struct Response: Decodable {
                struct Raw: Decodable {
                    struct Inquiry: Decodable { let productData: [UInt8] }
                    let inquiry: Inquiry
                }
                struct Parsed: Decodable {
                    struct EEPROM: Decodable {
                        struct Counts: Decodable {
                            let total, pickRoller, brakeRoller: UInt32?
                        }
                        let count: Counts?
                    }
                    let eep: EEPROM?
                }
                let raw: Raw
                let parsed: Parsed?
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let response = try? decoder.decode(Response.self, from: data),
                  let identity = VENS.Inquiry(data: response.raw.inquiry.productData),
                  ScanSnapModel.matching(inquiryProduct: identity.product) == .iX2500 else { return nil }
            inquiry = identity
            let count = response.parsed?.eep?.count
            pages = count?.total
            pickRoller = count?.pickRoller
            brakeRoller = count?.brakeRoller
        }
    }

    public static func hopperHasPaper(data: Data) -> Bool? {
        struct Response: Decodable {
            struct Status: Decodable { let dataType00: [UInt8] }
            let hardwareStatus: Status
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(Response.self, from: data) else { return nil }
        return VENS.hopperHasPaper(response.hardwareStatus.dataType00)
    }
}
