import CoreGraphics
import Foundation

/// Section 3.4: Character boxes -> line-grouped PDF user-space quads + normalized selected_text.
public enum QuadBuilder {
    /// Groups character bounding boxes (in unrotated PDF user space) into line quads:
    /// 1. Adjacent characters whose vertical centers differ by < 50% of character height are on the same line.
    /// 2. Merge each line into one rectangular quad (union of all character boxes in the line).
    /// 3. Round quad values to 3 decimal places.
    public static func buildQuads(from characterBoxes: [CGRect]) -> [Quad] {
        let validBoxes = characterBoxes.filter { !$0.isNull && !$0.isEmpty && $0.width > 0 && $0.height > 0 }
        guard !validBoxes.isEmpty else { return [] }

        var lineRects: [CGRect] = []
        var currentLine = validBoxes[0]
        var refHeight = validBoxes[0].height
        var refMidY = validBoxes[0].midY

        for box in validBoxes.dropFirst() {
            let heightRef = max(min(refHeight, box.height), 0.001)
            let verticalDiff = abs(box.midY - refMidY)
            if verticalDiff < 0.5 * heightRef {
                currentLine = currentLine.union(box)
                // Update running reference smoothly
                refMidY = currentLine.midY
                refHeight = (refHeight + box.height) * 0.5
            } else {
                lineRects.append(currentLine)
                currentLine = box
                refHeight = box.height
                refMidY = box.midY
            }
        }
        lineRects.append(currentLine)

        return lineRects.map { Quad(rect: $0).roundedTo3Decimals() }
    }

    /// Section 3.4 `selected_text` rules:
    /// - NFC-normalize the selection text;
    /// - Join lines with a single space (no space between CJK characters: if the last character of one line
    ///   and the first character of the next are both CJK characters, concatenate directly);
    /// - Trim leading and trailing whitespace;
    /// - Collapse runs of whitespace into a single space.
    public static func normalizeSelectedText(_ raw: String) -> String {
        let nfc = raw.folioNFC
        let rawLines = nfc
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { collapseHorizontalWhitespace($0) }
            .filter { !$0.isEmpty }

        guard !rawLines.isEmpty else { return "" }

        var result = rawLines[0]
        for line in rawLines.dropFirst() {
            if let lastScalar = result.unicodeScalars.last,
               let firstScalar = line.unicodeScalars.first,
               isCJK(lastScalar) && isCJK(firstScalar) {
                result += line
            } else {
                result += " " + line
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func collapseHorizontalWhitespace(_ s: String) -> String {
        let components = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return components.joined(separator: " ")
    }

    public static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)   // CJK Unified Ideographs
            || (0x3400...0x4DBF).contains(v)   // CJK Extension A
            || (0x20000...0x2A6DF).contains(v) // CJK Extension B
            || (0x3000...0x303F).contains(v)   // CJK Symbols and Punctuation
            || (0x3040...0x309F).contains(v)   // Hiragana
            || (0x30A0...0x30FF).contains(v)   // Katakana
            || (0xAC00...0xD7AF).contains(v)   // Hangul Syllables
            || (0xFF00...0xFFEF).contains(v)   // Halfwidth and Fullwidth Forms
    }
}
