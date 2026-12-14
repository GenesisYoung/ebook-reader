import Foundation

/// Lowercase hyphenated UUID v4 generator per Section 3.1.
public enum FolioUUID {
    public static func generate() -> String {
        UUID().uuidString.lowercased()
    }

    public static func isValid(_ value: String) -> Bool {
        guard value.count == 36, value == value.lowercased() else { return false }
        return UUID(uuidString: value) != nil
    }
}

/// UTC Unix milliseconds timestamps per Section 3.1.
public enum FolioTime {
    public static func nowMillis() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    }

    public static func millis(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }

    public static func date(fromMillis millis: Int64) -> Date {
        Date(timeIntervalSince1970: Double(millis) / 1000.0)
    }
}

public extension String {
    /// Unicode NFC normalization per Section 3.1.
    var folioNFC: String {
        precomposedStringWithCanonicalMapping
    }
}

public extension Double {
    /// Rounds to at most 3 decimal places per Section 3.1 / 3.4 / 3.6.
    func roundedTo3Decimals() -> Double {
        (self * 1000.0).rounded() / 1000.0
    }
}
