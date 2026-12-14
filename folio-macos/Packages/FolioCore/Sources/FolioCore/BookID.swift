import CryptoKit
import Foundation

public enum BookIDError: Error, LocalizedError, Sendable {
    case unreadableFile(String)
    case emptyFile
    case notAPDF

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let msg): return "Unable to read file: \(msg)"
        case .emptyFile: return "File is empty"
        case .notAPDF: return "File does not contain a valid %PDF- header"
        }
    }
}

/// Implements section 3.2 book identity hashing:
///   N = 4 MiB = 4,194,304 bytes
///   if size <= 2N:
///       SHA-256("folio-v1" || LE64(size) || entire file)
///   else:
///       SHA-256("folio-v1" || LE64(size) || first N bytes || last N bytes)
/// Output: 64 lowercase hexadecimal characters.
public enum BookID {
    public static let sampleSize: UInt64 = 4 * 1024 * 1024 // 4 MiB = 4,194,304
    public static let versionPrefix = Data("folio-v1".utf8)
    private static let chunkSize = 256 * 1024

    /// Streaming computation from a file URL using FileHandle seeks; never loads the entire file into memory.
    public static func compute(fileURL: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw BookIDError.unreadableFile(error.localizedDescription)
        }
        defer { try? handle.close() }

        let size: UInt64
        do {
            size = try handle.seekToEnd()
            try handle.seek(toOffset: 0)
        } catch {
            throw BookIDError.unreadableFile(error.localizedDescription)
        }

        var hasher = SHA256()
        hasher.update(data: versionPrefix)
        var leSize = size.littleEndian
        withUnsafeBytes(of: &leSize) { hasher.update(bufferPointer: $0) }

        if size <= 2 * sampleSize {
            try feed(handle: handle, count: size, into: &hasher)
        } else {
            try feed(handle: handle, count: sampleSize, into: &hasher)
            do {
                try handle.seek(toOffset: size - sampleSize)
            } catch {
                throw BookIDError.unreadableFile(error.localizedDescription)
            }
            try feed(handle: handle, count: sampleSize, into: &hasher)
        }

        return hexString(from: hasher.finalize())
    }

    /// Computes book_id from an in-memory Data buffer (for unit tests and small buffers).
    public static func compute(data: Data) -> String {
        let size = UInt64(data.count)
        var hasher = SHA256()
        hasher.update(data: versionPrefix)
        var leSize = size.littleEndian
        withUnsafeBytes(of: &leSize) { hasher.update(bufferPointer: $0) }

        let limit = Int(sampleSize)
        if size <= 2 * sampleSize {
            hasher.update(data: data)
        } else {
            hasher.update(data: data.prefix(limit))
            hasher.update(data: data.suffix(limit))
        }
        return hexString(from: hasher.finalize())
    }

    /// Checks whether a file has a `.pdf` extension (case-insensitive) and contains `%PDF-` within the first 1024 bytes (Section 2.2).
    public static func isValidPDFFile(at url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "pdf" else { return false }
        return hasPDFHeader(at: url)
    }

    /// Checks whether `%PDF-` appears anywhere within the first 1024 bytes of the file.
    public static func hasPDFHeader(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 1024), !prefix.isEmpty else { return false }
        let magic = Data("%PDF-".utf8)
        return prefix.range(of: magic) != nil
    }

    private static func feed(handle: FileHandle, count: UInt64, into hasher: inout SHA256) throws {
        var remaining = count
        while remaining > 0 {
            let toRead = Int(min(remaining, UInt64(chunkSize)))
            guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                throw BookIDError.unreadableFile("Unexpected EOF while hashing file")
            }
            hasher.update(data: chunk)
            remaining -= UInt64(chunk.count)
        }
    }

    private static func hexString(from digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
