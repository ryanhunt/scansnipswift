import Foundation
import ImageIO
import Security
import ScanSnipProtocol

/// Experimental iX2500 HTTPS client. Not yet checked on hardware. See docs/PROTOCOL-iX2500-WiFi.md.
public actor IX2500Scanner {
    private let host: String
    private let requiresDeviceCode: Bool
    private let fetch: @Sendable (URLRequest) async throws -> (Data, Int)
    private var running = false

    /// Uses system TLS trust by default. For a privately issued scanner certificate, supply the exact
    /// leaf certificate in DER format, verified independently by the owner. A mismatch fails closed.
    public init(scanner: DiscoveredScanner, trustedCertificate: Data? = nil) throws {
        if let trustedCertificate, SecCertificateCreateWithData(nil, trustedCertificate as CFData) == nil {
            throw ScannerError.setupRefused("Invalid iX2500 DER certificate")
        }
        try self.init(scanner: scanner) { request in
            try await Self.send(request, certificate: trustedCertificate)
        }
    }

    init(scanner: DiscoveredScanner, fetch: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) throws {
        guard scanner.model == .iX2500, scanner.wiFiProtocol == .iX2500,
              let status = scanner.announcement.ix2500Status,
              scanner.announcement.ipAddress.contains(where: { $0 != 0 }) else {
            throw ScannerError.unsupportedModel(scanner.announcement.model)
        }
        host = scanner.host
        requiresDeviceCode = status.requiresDeviceCode
        self.fetch = fetch
    }

    public func readInfo() async throws -> IX2500.Info {
        let data = try await request(IX2500.Read.info.rawValue)
        guard let info = IX2500.Info(data: data) else { throw ScannerError.unexpectedReply("iX2500 device info") }
        return info
    }

    public func hopperHasPaper() async throws -> Bool {
        let data = try await request(IX2500.Read.hardwareStatus.rawValue)
        guard let paper = IX2500.hopperHasPaper(data: data) else {
            throw ScannerError.unexpectedReply("iX2500 hardware status")
        }
        return paper
    }

    /// Scan a stack in colour at 300 dpi, front then back. Keep a random connector UUID per installation.
    /// Protected scanners require their provisioned device code. Supply an existing profile UUID if needed.
    /// Save each page before returning. Only after both callbacks succeed do we acknowledge that sheet.
    @discardableResult
    public func scan(connector: UUID, deviceCode: String? = nil, profile: UUID? = nil,
                     onPage: @Sendable (WiFiScanner.Page) async throws -> Void) async throws -> Int {
        guard !running else { throw ScannerError.alreadyScanning }
        guard !requiresDeviceCode || deviceCode?.isEmpty == false else { throw ScannerError.passwordRequired }
        running = true
        defer { running = false }

        let job = IX2500.Job(connector: connector, profile: profile)
        let session = try await perform(.create(requiresDeviceCode ? deviceCode : nil), job: job)
        guard let token = session?.sessionID, token.utf8.count == 32,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ScannerError.unexpectedReply("iX2500 session")
        }

        var cleanup: [IX2500.Job.Command] = [.close]
        let count: Int
        do {
            try await perform(.lock, job: job, token: token)
            cleanup.insert(.unlock, at: 0)
            try await perform(.register, job: job, token: token)
            // The feeder may have started even if the response to begin is lost.
            cleanup.insert(.end, at: 0)
            let start = try await perform(.begin, job: job, token: token)
            guard start?.detected == "success" else { throw ScannerError.commandFailed("iX2500 begin", nil) }
            count = try await receive(job, token: token, onPage: onPage)
        } catch {
            if case .end = cleanup.first { cleanup.insert(.cancel, at: 0) }
            try? await finish(cleanup, job: job, token: token)
            throw error
        }
        try await finish(cleanup, job: job, token: token)
        return count
    }

    // An unstructured task can still send end, unlock and delete after the caller cancels.
    private func finish(_ commands: [IX2500.Job.Command], job: IX2500.Job, token: String) async throws {
        try await Task {
            var failure: (any Error)?
            for command in commands {
                do { try await perform(command, job: job, token: token) }
                catch { if failure == nil { failure = error } }
            }
            if let failure { throw failure }
        }.value
    }

    private func receive(_ job: IX2500.Job, token: String,
                         onPage: @Sendable (WiFiScanner.Page) async throws -> Void) async throws -> Int {
        for block in stride(from: 1, through: 9997, by: 2) {
            let reply = try await perform(.metadata(block), job: job, token: token)
            guard let pair = reply?.metadata, pair.count == 2,
                  pair[0].source.map({ $0 == "front" }) ?? true,
                  pair[1].source.map({ $0 == "back" }) ?? true else {
                throw ScannerError.unexpectedReply("iX2500 duplex metadata")
            }
            // Home uses record 1 for the sheet, including its final flag and READ 80 page height.
            guard pair[1].detected == "success", pair[0].detected.map({ $0 == "success" }) ?? true,
                  !pair.contains(where: { $0.multifeed == 1 }) else {
                throw ScannerError.commandFailed("iX2500 sheet", nil)
            }
            guard let last = pair[1].last, let lines = pair[1].pageSize?.lines, (1...65535).contains(lines) else {
                throw ScannerError.unexpectedReply("iX2500 sheet size or end flag")
            }
            let front = try await image(block, lines: lines, job: job, token: token)
            let back = try await image(block + 1, lines: lines, job: job, token: token)
            try Task.checkCancellation()
            try await onPage(.init(index: block - 1, format: .jpeg, data: front, side: .front, sheet: block / 2))
            try Task.checkCancellation()
            try await onPage(.init(index: block, format: .jpeg, data: back, side: .back, sheet: block / 2))
            try await perform(.acknowledge(block), job: job, token: token)
            if last { return block + 1 }
        }
        throw ScannerError.unexpectedReply("iX2500 image block limit")
    }

    private func image(_ block: Int, lines: Int, job: IX2500.Job, token: String) async throws -> Data {
        let path = try job.request(.image(block)).path
        let bytes = try await request(path, token: token, command: .image(block))
        let jpeg = Array(bytes)
        guard jpeg.suffix(2) == [0xFF, 0xD9], let size = FujitsuUSB.jpegSize(jpeg),
              size.width > 0, size.height > 0 else { throw ScannerError.unexpectedReply("iX2500 JPEG") }
        let page = Data(FujitsuUSB.cutting(jpeg, to: lines))
        guard let source = CGImageSourceCreateWithData(page as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil else {
            throw ScannerError.unexpectedReply("iX2500 JPEG data")
        }
        return page
    }

    @discardableResult
    private func perform(_ command: IX2500.Job.Command, job: IX2500.Job, token: String? = nil) async throws -> IX2500.Reply? {
        let (path, body) = try job.request(command)
        for attempt in 1...3 {
            let data = try await request(path, body: body, token: token, command: command)
            if data.isEmpty { return nil }
            guard let reply = try? JSONDecoder().decode(IX2500.Reply.self, from: data) else {
                throw ScannerError.unexpectedReply("iX2500 JSON")
            }
            guard let code = reply.errorCode, code != 0 else { return reply }
            guard case .metadata = command, code == 1 else {
                throw ScannerError.unexpectedStatus("iX2500 API " + command.stage, UInt32(truncatingIfNeeded: code))
            }
            if attempt < 3 { try await Task.sleep(for: .milliseconds(500)) }
        }
        throw ScannerError.timedOut("iX2500 metadata")
    }

    private func request(_ path: String, body: Data? = nil, token: String? = nil,
                         command: IX2500.Job.Command? = nil) async throws -> Data {
        let timeout: TimeInterval = switch command {
        case .begin: 40
        case .metadata: 20
        case .image: 30
        default: 10
        }
        let operation = command.map { "iX2500 HTTPS " + $0.stage } ?? "iX2500 HTTPS"
        try Task.checkCancellation()
        guard let url = URL(string: "https://" + host + path) else {
            throw ScannerError.network("invalid iX2500 address")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if case .image = command {
            request.setValue("image/jpeg, application/octet-stream", forHTTPHeaderField: "Accept")
        } else {
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        do {
            let (data, status) = try await fetch(request)
            // scan_control_image_info::get_ (0V00) reports "no image yet" as INTERNAL_ERROR, code 1.
            if case .metadata = command, status == 500, (try? JSONDecoder().decode(IX2500.Reply.self, from: data))?.errorCode == 1 {
                return data
            }
            guard status == 200 else { throw ScannerError.unexpectedStatus(operation, UInt32(clamping: status)) }
            return data
        } catch let error as ScannerError { throw error }
        catch {
            try Task.checkCancellation()
            // URL errors can include the connector ID and request URL.
            throw ScannerError.network("\(operation) (\((error as NSError).code))")
        }
    }

    private final class Trust: NSObject, URLSessionTaskDelegate {
        let certificate: Data?
        init(_ certificate: Data?) { self.certificate = certificate }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
                return (.cancelAuthenticationChallenge, nil)
            }
            guard let certificate else { return (.performDefaultHandling, nil) }
            guard let trust = challenge.protectionSpace.serverTrust,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first, SecCertificateCopyData(leaf) as Data == certificate else {
                return (.cancelAuthenticationChallenge, nil)
            }
            return (.useCredential, URLCredential(trust: trust))
        }
    }

    private static func send(_ request: URLRequest, certificate: Data?) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: Trust(certificate), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ScannerError.unexpectedReply("iX2500 HTTPS") }
        let json = request.value(forHTTPHeaderField: "Accept") == "application/json"
        guard http.statusCode == 200 || (json && http.statusCode == 500) else { return (Data(), http.statusCode) }
        let limit = json ? 1 << 20 : 64 << 20
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw ScannerError.unexpectedReply("oversized iX2500 response") }
            data.append(byte)
        }
        return (data, http.statusCode)
    }
}

private extension IX2500.Job.Command {
    // Never interpolate a command or a full URL in diagnostics. They may contain a code or local ID.
    var stage: String {
        switch self {
        case .create: "create session"
        case .lock: "lock"
        case .register: "register task"
        case .begin: "begin"
        case .metadata: "metadata"
        case .image: "image"
        case .acknowledge: "acknowledge"
        case .cancel: "cancel"
        case .end: "end"
        case .unlock: "unlock"
        case .close: "close session"
        }
    }
}
