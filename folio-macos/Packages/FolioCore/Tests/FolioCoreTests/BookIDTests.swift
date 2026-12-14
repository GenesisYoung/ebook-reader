import Foundation
import Testing
@testable import FolioCore

@Suite("BookID Content Hash (Section 3.2)")
struct BookIDTests {
    private static func makeVectorData(size: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in 0..<size {
            bytes[i] = UInt8(i % 251)
        }
        return Data(bytes)
    }

    @Test("Matches all 3 Section 3.2 test vectors via in-memory Data and streaming FileHandle")
    func testAllSpecVectors() throws {
        let vectors: [(size: Int, expected: String)] = [
            (1_000, "eca576da988d7a0fd4226789df3984c8bd97eb065777fbf334ede89a60369082"),
            (8_388_608, "9c49696adba5b7218f95f3c71e6977baf06f73bfe845f5133ed25b8a9ba1a9d8"),
            (10_485_760, "c1f1ba7af5ca43cc676005e7316fceb96cb35c437956df172ebad5511884a436"),
        ]

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-bookid-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        for v in vectors {
            let data = Self.makeVectorData(size: v.size)
            #expect(BookID.compute(data: data) == v.expected)

            let fileURL = tmpDir.appendingPathComponent("vec-\(v.size).bin")
            try data.write(to: fileURL)
            let streamingHash = try BookID.compute(fileURL: fileURL)
            #expect(streamingHash == v.expected)
            #expect(streamingHash.count == 64)
            #expect(streamingHash == streamingHash.lowercased())
        }
    }

    @Test("Matches shared/book_id_vectors.json")
    func testSharedVectorsJSON() throws {
        let sharedURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // FolioCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // FolioCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // folio-macos
            .appendingPathComponent("shared/book_id_vectors.json")

        struct VectorFile: Decodable {
            struct Entry: Decodable {
                let size: Int
                let expected_book_id: String
            }
            let vectors: [Entry]
        }

        let raw = try Data(contentsOf: sharedURL)
        let parsed = try JSONDecoder().decode(VectorFile.self, from: raw)
        #expect(parsed.vectors.count == 3)
        for entry in parsed.vectors {
            let data = Self.makeVectorData(size: entry.size)
            #expect(BookID.compute(data: data) == entry.expected_book_id)
        }
    }

    @Test("PDF header check accepts %PDF- within first 1024 bytes")
    func testPDFHeaderDetection() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-pdfhdr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let validURL = tmpDir.appendingPathComponent("good.PDF")
        var padded = Data(repeating: 0x20, count: 128)
        padded.append(Data("%PDF-1.7\n".utf8))
        try padded.write(to: validURL)
        #expect(BookID.isValidPDFFile(at: validURL))

        let tooLateURL = tmpDir.appendingPathComponent("late.pdf")
        var late = Data(repeating: 0x20, count: 1100)
        late.append(Data("%PDF-1.7\n".utf8))
        try late.write(to: tooLateURL)
        #expect(!BookID.isValidPDFFile(at: tooLateURL))

        let wrongExtURL = tmpDir.appendingPathComponent("note.txt")
        try Data("%PDF-1.7\n".utf8).write(to: wrongExtURL)
        #expect(!BookID.isValidPDFFile(at: wrongExtURL))
    }
}
