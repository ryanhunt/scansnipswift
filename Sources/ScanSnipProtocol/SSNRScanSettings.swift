extension SSNR {
    /// One `scan_info` entry of a touch-panel profile: the settings a person picks on the panel for a tile. The panel
    /// offers the values its `_select` lists allow. ScanSnap Home always tells the scanner colour, both sides and an
    /// automatic size, and applies these settings on the computer (2026-12-06); so does this package
    /// (`followsPanelSettings`).
    ///
    /// Changed on the iX1500's panel to simplex and black and white (firmware AB00, 2026-12-13), the tile's
    /// `panelProfile` reply had `paper_handling` `single` and `color_mode` `monochrome`.
    public struct ScanSettings: Sendable, Equatable, Decodable {
        /// `doc_type`: `document`, `card`, `receipt`, `photo` or `unclassified`.
        public let documentType: String?
        /// `color_mode`, or nil for a value this package does not know.
        public let colorMode: ColorMode?
        /// `paper_handling`, or nil for a value this package does not know.
        public let sides: Sides?
        /// `resolution`, or nil for a value this package does not know.
        public let quality: Quality?

        public init(documentType: String? = "document", colorMode: ColorMode?, sides: Sides?, quality: Quality?) {
            self.documentType = documentType
            self.colorMode = colorMode
            self.sides = sides
            self.quality = quality
        }

        public enum ColorMode: String, Sendable, Equatable {
            case automatic = "auto", color, gray, blackAndWhite = "monochrome"
        }

        public enum Sides: String, Sendable, Equatable {
            case both, front = "single"
        }

        /// The panel's image quality. PFU's help gives Normal 150 dpi (300 in black and white), Better 200 (400), Best
        /// 300 (600) and Excellent 600 (1200). `normal`, `fine`, `superfine` and `excellent` show as Normal, Better,
        /// Best and Excellent (each written to a tile and read on the iX1500's panel, 2026-12-13).
        public enum Quality: String, Sendable, Equatable {
            case automatic = "auto", normal, better = "fine", best = "superfine", excellent

            /// The level whose resolution is `resolution` dpi (colour and grey 150, 200, 300, 600; black and white 300,
            /// 400, 600), or nil for any other: to show an app's resolution on a tile.
            public init?(resolution: Int, blackAndWhite: Bool) {
                let levels: [Quality] = blackAndWhite ? [.normal, .better, .best] : [.normal, .better, .best, .excellent]
                guard let level = levels.first(where: { $0.resolution(blackAndWhite: blackAndWhite) == resolution })
                else { return nil }
                self = level
            }

            /// The resolution of the level in dpi, or nil for automatic. Black and white is twice colour's, up to
            /// 600: the iX1500 has no 1200 dpi (2026-12-12).
            public func resolution(blackAndWhite: Bool) -> Int? {
                switch self {
                case .automatic: nil
                case .normal: blackAndWhite ? 300 : 150
                case .better: blackAndWhite ? 400 : 200
                case .best: blackAndWhite ? 600 : 300
                case .excellent: 600
                }
            }
        }

        enum CodingKeys: String, CodingKey {
            case documentType = "doc_type", colorMode = "color_mode", sides = "paper_handling", quality = "resolution"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            documentType = try container.decodeIfPresent(String.self, forKey: .documentType)
            colorMode = try container.decodeIfPresent(String.self, forKey: .colorMode).flatMap(ColorMode.init(rawValue:))
            sides = try container.decodeIfPresent(String.self, forKey: .sides).flatMap(Sides.init(rawValue:))
            quality = try container.decodeIfPresent(String.self, forKey: .quality).flatMap(Quality.init(rawValue:))
        }

        /// `parameters` changed to follow these settings over Wi-Fi: black and white for `monochrome`, colour for
        /// `color`, the level's resolution (black and white at an automatic level takes twice the app's colour resolution,
        /// 300 to 600, as the levels pair them), and whether to keep the backs. Grey has no Wi-Fi mode, so it stays as
        /// `parameters` has it; an automatic value keeps the app's. A combination the scanner does not take
        /// (`ScanParameters.isValid`) gives `parameters` unchanged.
        public func applied(to parameters: VENS.ScanParameters) -> (parameters: VENS.ScanParameters, includeBacks: Bool?) {
            var sent = parameters
            switch colorMode {
            case .blackAndWhite: sent.colorMode = .blackAndWhite
            case .color: sent.colorMode = .color
            case .gray, .automatic, nil: break
            }
            if let resolution = quality?.resolution(blackAndWhite: sent.colorMode == .blackAndWhite) {
                sent.resolution = resolution
            } else if sent.colorMode == .blackAndWhite, parameters.colorMode != .blackAndWhite {
                // The app's colour resolution, as the same level in black and white: twice it, 300 to 600.
                sent.resolution = VENS.ScanParameters.blackAndWhiteResolutions.first { $0 >= parameters.resolution * 2 }
                    ?? 600
            } else if sent.colorMode == .color, parameters.colorMode == .blackAndWhite {
                sent.resolution = parameters.resolution / 2
            }
            if !sent.isValid { sent = parameters }
            return (sent, sides.map { $0 == .both })
        }
    }
}
