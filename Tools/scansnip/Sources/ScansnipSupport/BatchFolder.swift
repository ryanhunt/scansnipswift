import Darwin
import Foundation

/// One batch's files, in a new folder of its own, so a later or simultaneous batch cannot replace them.
public struct BatchFolder: Sendable {
    public let url: URL
    /// Writes a new file's bytes to its open descriptor (tests pass one that fails).
    private let write: @Sendable (Data, Int32) throws -> Void

    /// Makes `<prefix>-<yyyyMMdd-HHmmss>` in `directory`, or that name with `-2`, `-3` and so on when it is taken, also
    /// by another process making its own at the same moment. Makes `directory` first if it is missing.
    public static func create(in directory: URL, prefix: String = "scan", date: Date = Date(),
                              timeZone: TimeZone = .current) throws -> BatchFolder {
        try create(in: directory, prefix: prefix, date: date, timeZone: timeZone) { data, descriptor in
            try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: data)
        }
    }

    static func create(in directory: URL, prefix: String, date: Date, timeZone: TimeZone,
                       write: @escaping @Sendable (Data, Int32) throws -> Void) throws -> BatchFolder {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(prefix)-\(format.string(from: date))"
        var number = 1
        while true {
            let url = directory.appending(path: number == 1 ? name : "\(name)-\(number)", directoryHint: .isDirectory)
            do {
                // Without intermediate directories this fails if anything has the name, so a check first is not needed
                // (and would leave a gap for another process).
                try files.createDirectory(at: url, withIntermediateDirectories: false)
                return BatchFolder(url: url, write: write)
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }

    /// Throws if no batch folder can be made in `directory`, which it makes if it is missing. For a command that waits for
    /// the Scan button: a wrong or full `--out` shows before a sheet is fed, not after.
    public static func check(_ directory: URL) throws {
        try create(in: directory).removeIfEmpty()
    }

    /// Saves `data` as a new file and returns its URL. Never replaces a file. When the bytes cannot all be written, the
    /// incomplete file is removed and the files saved before it stay.
    @discardableResult
    public func save(_ data: Data, as name: String) throws -> URL {
        let file = url.appending(path: name, directoryHint: .notDirectory)
        // O_EXCL: the call that makes the file fails if it is there already.
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { throw SaveError(file: file.relativePath, reason: Self.lastError()) }
        do {
            try write(data, descriptor)
        } catch {
            close(descriptor)
            unlink(file.path)
            throw SaveError(file: file.relativePath, reason: error.localizedDescription)
        }
        // A network volume can report a failed write only here.
        guard close(descriptor) == 0 else {
            let reason = Self.lastError()
            unlink(file.path)
            throw SaveError(file: file.relativePath, reason: reason)
        }
        return file
    }

    /// Removes the folder if nothing was saved in it.
    public func removeIfEmpty() {
        rmdir(url.path)  // refuses a folder that holds anything
    }

    private static func lastError() -> String { String(cString: strerror(errno)) }

    /// A page that was scanned and not saved.
    public struct SaveError: Error, Equatable, CustomStringConvertible {
        public let file: String
        public let reason: String
        public var description: String { "could not save \(file): \(reason). Pages saved before it are kept" }
    }
}
