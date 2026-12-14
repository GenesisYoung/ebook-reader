import Combine
import FolioCore
import Foundation
import PDFKit

public struct SearchMatch: Identifiable, Equatable, Sendable {
    public let id: String
    public let pageIndex: Int
    public let pageLabel: String
    public let rangeLocation: Int
    public let rangeLength: Int
    public let prefix: String
    public let matchedText: String
    public let suffix: String

    public func buildSelection(in doc: PDFDocument) -> PDFSelection? {
        guard let page = doc.page(at: pageIndex) else { return nil }
        return page.selection(for: NSRange(location: rangeLocation, length: rangeLength))
    }
}

/// Section 2.6: Non-blocking streaming background full-text search using a separate `PDFDocument`.
@MainActor
public final class SearchController: ObservableObject {
    @Published public var query: String = "" {
        didSet { scheduleSearch() }
    }
    @Published public var matchCase: Bool = false {
        didSet { scheduleSearch() }
    }
    @Published public var wholeWords: Bool = false {
        didSet { scheduleSearch() }
    }
    @Published public private(set) var matches: [SearchMatch] = []
    @Published public private(set) var currentMatchIndex: Int?
    @Published public private(set) var isSearching: Bool = false
    @Published public private(set) var scannedPages: Int = 0
    @Published public private(set) var totalPages: Int = 0
    @Published public private(set) var hasNoTextLayer: Bool = false

    private var fileURL: URL?
    private var password: String?
    private var pageLabels: [String] = []
    private var debounceTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var textCheckTask: Task<Void, Never>?

    public init() {}

    public func configure(
        url: URL,
        password: String?,
        pageCount: Int,
        pageLabels: [String],
        isKnownScanned: Bool
    ) {
        reset()
        self.fileURL = url
        self.password = password
        self.totalPages = pageCount
        self.pageLabels = pageLabels
        self.hasNoTextLayer = isKnownScanned

        if !isKnownScanned {
            // Section 2.6: Check first 5 pages asynchronously to detect missing text layer
            textCheckTask = Task.detached(priority: .utility) { [weak self] in
                guard let doc = PDFDocument(url: url) else { return }
                if doc.isLocked, let password {
                    _ = doc.unlock(withPassword: password)
                }
                let checkCount = min(doc.pageCount, 5)
                var hasAnyText = false
                for i in 0..<checkCount {
                    if let s = doc.page(at: i)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                        hasAnyText = true
                        break
                    }
                }
                let foundText = hasAnyText
                await MainActor.run { [weak self] in
                    self?.hasNoTextLayer = !foundText
                }
            }
        }
    }

    public func reset() {
        debounceTask?.cancel()
        searchTask?.cancel()
        textCheckTask?.cancel()
        debounceTask = nil
        searchTask = nil
        textCheckTask = nil
        query = ""
        matches = []
        currentMatchIndex = nil
        isSearching = false
        scannedPages = 0
        totalPages = 0
        hasNoTextLayer = false
        fileURL = nil
        password = nil
        pageLabels = []
    }

    public func clearResults() {
        debounceTask?.cancel()
        searchTask?.cancel()
        matches = []
        currentMatchIndex = nil
        isSearching = false
        scannedPages = 0
    }

    private func scheduleSearch() {
        debounceTask?.cancel()
        searchTask?.cancel()

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            matches = []
            currentMatchIndex = nil
            isSearching = false
            scannedPages = 0
            return
        }

        // Section 2.6: Start searching 300 ms after typing stops
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.startBackgroundSearch(term: trimmed)
        }
    }

    private func startBackgroundSearch(term: String) {
        guard let url = fileURL else { return }
        let pwd = password
        let labels = pageLabels
        let caseSensitive = matchCase
        let wholeWord = wholeWords
        let searchStart = CFAbsoluteTimeGetCurrent()

        matches = []
        currentMatchIndex = nil
        scannedPages = 0
        isSearching = true

        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let doc = PDFDocument(url: url) else {
                await MainActor.run { [weak self] in self?.isSearching = false }
                return
            }
            if doc.isLocked, let pwd {
                _ = doc.unlock(withPassword: pwd)
            }
            let total = doc.pageCount
            var recordedFirst = false
            var options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive, .widthInsensitive]
            if !caseSensitive {
                options.insert(.diacriticInsensitive)
            }

            var batch: [SearchMatch] = []
            var matchCounter = 0

            for pageIdx in 0..<total {
                if Task.isCancelled { return }
                let pageText = doc.page(at: pageIdx)?.string ?? ""
                if !pageText.isEmpty {
                    let nsText = pageText as NSString
                    var searchRange = NSRange(location: 0, length: nsText.length)
                    while searchRange.location < nsText.length {
                        let found = nsText.range(of: term, options: options, range: searchRange)
                        if found.location == NSNotFound { break }

                        var accepted = true
                        if wholeWord {
                            accepted = Self.isWholeWord(in: nsText, range: found)
                        }

                        if accepted {
                            let snippet = Self.extractSnippet(in: nsText, matchRange: found)
                            let label = pageIdx < labels.count ? labels[pageIdx] : "\(pageIdx + 1)"
                            let match = SearchMatch(
                                id: "\(pageIdx)-\(found.location)-\(matchCounter)",
                                pageIndex: pageIdx,
                                pageLabel: label,
                                rangeLocation: found.location,
                                rangeLength: found.length,
                                prefix: snippet.prefix,
                                matchedText: snippet.matched,
                                suffix: snippet.suffix
                            )
                            batch.append(match)
                            matchCounter += 1

                            if !recordedFirst {
                                recordedFirst = true
                                let firstMs = (CFAbsoluteTimeGetCurrent() - searchStart) * 1000.0
                                PerfLogger.shared.record(metric: "perf.search_first_result_ms", valueMs: firstMs, detail: "term=\(term)")
                            }
                        }

                        let nextLoc = found.location + max(found.length, 1)
                        searchRange = NSRange(location: nextLoc, length: nsText.length - nextLoc)
                    }
                }

                // Stream results incrementally so UI updates before scan completes
                if !batch.isEmpty || pageIdx % 10 == 9 || pageIdx == total - 1 {
                    let delivered = batch
                    batch = []
                    let scanned = pageIdx + 1
                    await MainActor.run { [weak self] in
                        guard let self, !Task.isCancelled else { return }
                        if !delivered.isEmpty {
                            self.matches.append(contentsOf: delivered)
                            if self.currentMatchIndex == nil {
                                self.currentMatchIndex = 0
                            }
                        }
                        self.scannedPages = scanned
                    }
                }
            }

            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.isSearching = false
                self.scannedPages = total
            }
        }
    }

    public func selectResult(at index: Int) -> SearchMatch? {
        guard index >= 0, index < matches.count else { return nil }
        currentMatchIndex = index
        return matches[index]
    }

    public func nextResultIndex() -> Int? {
        guard !matches.isEmpty else { return nil }
        let next = ((currentMatchIndex ?? -1) + 1) % matches.count
        currentMatchIndex = next
        return next
    }

    public func previousResultIndex() -> Int? {
        guard !matches.isEmpty else { return nil }
        let prev = ((currentMatchIndex ?? 0) - 1 + matches.count) % matches.count
        currentMatchIndex = prev
        return prev
    }

    private nonisolated static func isWholeWord(in text: NSString, range: NSRange) -> Bool {
        let alnum = CharacterSet.alphanumerics
        if range.location > 0 {
            let prevChar = text.character(at: range.location - 1)
            if let scalar = Unicode.Scalar(prevChar), alnum.contains(scalar) {
                return false
            }
        }
        let end = range.location + range.length
        if end < text.length {
            let nextChar = text.character(at: end)
            if let scalar = Unicode.Scalar(nextChar), alnum.contains(scalar) {
                return false
            }
        }
        return true
    }

    private nonisolated static func extractSnippet(in text: NSString, matchRange: NSRange) -> (prefix: String, matched: String, suffix: String) {
        let contextLen = 30
        let start = max(0, matchRange.location - contextLen)
        let prefixRange = NSRange(location: start, length: matchRange.location - start)
        let suffixStart = matchRange.location + matchRange.length
        let suffixLen = min(contextLen, max(0, text.length - suffixStart))
        let suffixRange = NSRange(location: suffixStart, length: suffixLen)

        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        }

        let pre = (start > 0 ? "…" : "") + clean(text.substring(with: prefixRange))
        let mid = clean(text.substring(with: matchRange))
        let suf = clean(text.substring(with: suffixRange)) + (suffixStart + suffixLen < text.length ? "…" : "")
        return (pre, mid, suf)
    }
}
