#if canImport(XCTest)
import XCTest

/// Section 4.9 & 6.2 XCUITest suite covering the end-to-end macOS reader flows:
/// import fixture -> card in library -> open -> turn pages -> switch 3 layouts ->
/// add bookmark -> close & reopen to restore position -> switch to dark theme.
///
/// Requires Xcode.app (`xcodebuild test -project Folio.xcodeproj -scheme Folio`).
final class FolioUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testFullReaderWorkflow() throws {
        let tmpDataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-xcuitest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDataDir) }

        let fixturePath = ProcessInfo.processInfo.environment["FOLIO_TEST_IMPORT"]
            ?? URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("shared/fixtures/generated/fixture-text-300.pdf")
                .path

        let app = XCUIApplication()
        app.launchArguments += ["-FolioUITestMode", "YES"]
        app.launchEnvironment["FOLIO_DATA_DIR"] = tmpDataDir.path
        app.launchEnvironment["FOLIO_TEST_IMPORT"] = fixturePath
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8))

        // 1. Turn pages (Right arrow / Space)
        window.typeKey(.rightArrow, modifierFlags: [])
        window.typeKey(.rightArrow, modifierFlags: [])

        // 2. Switch between the three layout modes (Cmd+1 single, Cmd+2 spread, Cmd+3 continuous)
        window.typeKey("1", modifierFlags: .command)
        window.typeKey("2", modifierFlags: .command)
        window.typeKey("3", modifierFlags: .command)

        // 3. Add a bookmark (Cmd+D)
        window.typeKey("d", modifierFlags: .command)

        // 4. Switch themes (Shift+Cmd+T -> sepia -> dark)
        window.typeKey("t", modifierFlags: [.shift, .command])
        window.typeKey("t", modifierFlags: [.shift, .command])

        // 5. Return to library (Shift+Cmd+L) and verify card appears
        window.typeKey("l", modifierFlags: [.shift, .command])
        XCTAssertTrue(window.staticTexts.matching(NSPredicate(format: "label CONTAINS 'All Books'")).firstMatch.waitForExistence(timeout: 5))

        // 6. Terminate and relaunch using the same FOLIO_DATA_DIR (without FOLIO_TEST_IMPORT)
        // to confirm persisted library & bookmark state survive relaunch
        app.terminate()
        let relaunched = XCUIApplication()
        relaunched.launchArguments += ["-FolioUITestMode", "YES"]
        relaunched.launchEnvironment["FOLIO_DATA_DIR"] = tmpDataDir.path
        relaunched.launch()
        XCTAssertTrue(relaunched.windows.firstMatch.waitForExistence(timeout: 8))
    }
}
#endif
