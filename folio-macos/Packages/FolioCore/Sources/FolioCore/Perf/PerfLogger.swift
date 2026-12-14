import Foundation
import os

public struct PerfMeasurement: Equatable, Sendable {
    public var metric: String
    public var valueMs: Double
    public var detail: String?
    public var timestampMs: Int64

    public init(metric: String, valueMs: Double, detail: String? = nil, timestampMs: Int64 = FolioTime.nowMillis()) {
        self.metric = metric
        self.valueMs = valueMs
        self.detail = detail
        self.timestampMs = timestampMs
    }
}

/// Section 2.10 structured performance instrumentation (`perf.open_first_page_ms`, `perf.import_ms`, `perf.page_turn_ms`, etc.).
public final class PerfLogger: @unchecked Sendable {
    public static let shared = PerfLogger()

    private let logger = Logger(subsystem: "dev.genesisyoung.Folio", category: "perf")
    private let lock = NSLock()
    private var records: [PerfMeasurement] = []
    private var logFileURL: URL?

    public init(logFileURL: URL? = nil) {
        self.logFileURL = logFileURL
    }

    public func configureLogFile(_ url: URL?) {
        lock.lock()
        self.logFileURL = url
        lock.unlock()
    }

    public func record(metric: String, valueMs: Double, detail: String? = nil) {
        let m = PerfMeasurement(metric: metric, valueMs: valueMs, detail: detail)
        lock.lock()
        records.append(m)
        let fileURL = logFileURL
        lock.unlock()

        let suffix = detail.map { " (\($0))" } ?? ""
        let line = String(format: "%@=%.2f%@", metric, valueMs, suffix)
        logger.notice("\(line, privacy: .public)")

        if let fileURL {
            let lineWithNewline = "\(m.timestampMs) \(line)\n"
            if let data = lineWithNewline.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: fileURL.path),
                   let handle = try? FileHandle(forWritingTo: fileURL) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: fileURL)
                }
            }
        }
    }

    public func snapshot() -> [PerfMeasurement] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    public func clear() {
        lock.lock()
        records.removeAll()
        lock.unlock()
    }
}
