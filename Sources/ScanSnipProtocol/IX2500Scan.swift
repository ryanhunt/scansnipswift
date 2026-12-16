import Foundation

// Interoperability facts from ScanSnap Home 4.2.0 (SSDevCtlIris, SSNetworkComFrwk) and iX2500
// firmware 0V00 (libweb_api, scan_control). See docs/PROTOCOL-iX2500-WiFi.md. No hardware checks yet.
extension IX2500 {
    /// IDs on this API are UUIDs without separators. A connector belongs to the app installation.
    package struct Job: Sendable {
        let localID: String
        let profileID: String?

        package init(connector: UUID, profile: UUID?) {
            localID = connector.uuidString.replacingOccurrences(of: "-", with: "")
            profileID = profile?.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }

        private var connector: [String: String] { ["local_id": localID] }

        package enum Command: Sendable {
            case create(String?), close
            case lock, unlock
            case register, begin, cancel, end
            case metadata(Int), image(Int), acknowledge(Int)
        }

        /// GET has no body. A POST always has a mode. Acknowledgements cover one duplex pair only.
        package func request(_ command: Command) throws -> (path: String, body: Data?) {
            let root = "/api/v2/"
            let scan = root + "scan-control/"
            func post(_ path: String, _ mode: String, _ parameters: [String: Any]? = nil) throws -> (String, Data) {
                var object: [String: Any] = ["mode": mode]
                object["parameters"] = parameters
                return (path, try JSONSerialization.data(withJSONObject: object))
            }
            switch command {
            case .create(let code):
                var parameters: [String: Any] = ["access_mode": 0, "timeout_minute": 1, "connector_id": connector]
                parameters["password"] = code
                return try post(root + "session/", "create", parameters)
            case .close:
                return try post(root + "session/", "delete")
            case .lock, .unlock:
                let occupier: [String: Any] = ["local_id": localID, "function_type": 1]
                // Home also supplies system_time, which changes the clock even if the lock fails.
                if case .lock = command {
                    return try post(root + "init-function/device/", "lock", ["occupier_info": occupier])
                }
                return try post(root + "term-function/device/", "unlock", ["occupier_info": occupier])
            case .register:
                return try post(scan + "task/", "register", ["connector_id": connector, "task": Self.task])
            case .begin:
                let other: [String: Any] = profileID.map { ["prof_id": $0, "manual_combine": false] } ?? [:]
                return try post(scan, "begin", ["connector_id": connector, "control_function": [String: Int](),
                                                "other_info": other])
            case .cancel:
                return try post(scan, "cancel", ["connector_id": connector, "control_function": [String: Int]()])
            case .end:
                return try post(scan, "end", ["connector_id": connector])
            case .metadata(let block):
                return (scan + "images/info?mode=duplex&image_block_num=\(block)&local_id=\(localID)", nil)
            case .image(let block):
                return (scan + "images?mode=0&image_block_num=\(block)&local_id=\(localID)", nil)
            case .acknowledge(let block):
                return try post(scan + "images/", "delete",
                                ["connector_id": connector, "image_block_num": block,
                                 "last_image_block_num": block + 1, "image_part_num": 0])
            }
        }

        private static var task: [String: Any] {
            let window = FujitsuUSB.RicohWindow(resolution: 300)
            let modePages: [[String: Any]] = window.modePages.map {
                ["parameter_list_length": $0.count, "mode_page": $0]
            }
            let setWindow: [String: Any] = [
                "transfer_length": window.windowData.count, "window_descriptor_block_length": 96,
                "data": window.descriptors.map { ["window_descriptor_block": $0] }
            ]
            let gamma: [String: Any] = ["transfer_length": window.gamma.count, "transfer_data_type": 0x83,
                                        "data": window.gamma]
            let streams: [String: Any] = ["mode_select": modePages, "set_window": setWindow,
                                          "send": [gamma], "scanner_control": [["function_type": 1]]]
            return ["streams": streams]
        }
    }
}

extension IX2500 {
    /// Only the fields needed by the scan client. The rest can contain device and user information.
    package struct Reply: Decodable {
        package let sessionID: String?
        package let errorCode: Int?
        package let detected: String?
        package let metadata: [Record]?

        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id", errorCode = "error_code", detected, metadata
        }

        package struct Record: Decodable {
            struct Address: Decodable { let source: String? }
            struct Image: Decodable { let read80: [UInt8]? }
            struct Details: Decodable {
                let detected: String?
                let end_of_scan: Flag?
                let multifeed: Flag?
            }
            let address: Address?
            let image: Image?
            let other_info: Details?

            // Firmware's template writes strings. Home also tests numeric multifeed states.
            struct Flag: Decodable {
                let value: Int
                init(from decoder: any Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let bool = try? container.decode(Bool.self) { value = bool ? 1 : 0 }
                    else if let number = try? container.decode(Int.self) { value = number }
                    else {
                        switch try container.decode(String.self) {
                        case "true", "1": value = 1
                        case "false", "0": value = 0
                        case "2": value = 2
                        default: throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid flag")
                        }
                    }
                }
            }

            package var source: String? { address?.source }
            package var detected: String? { other_info?.detected }
            package var last: Bool? {
                guard let flag = other_info?.end_of_scan?.value, flag == 0 || flag == 1 else { return nil }
                return flag == 1
            }
            package var multifeed: Int? { other_info?.multifeed?.value }
            package var pageSize: FujitsuUSB.PageSize? { image?.read80.flatMap(FujitsuUSB.PageSize.init(data:)) }
        }
    }
}
