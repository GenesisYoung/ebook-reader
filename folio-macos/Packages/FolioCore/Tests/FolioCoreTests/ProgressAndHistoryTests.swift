import Testing
@testable import FolioCore

@Suite("Progress Calculation, Zoom Steps, and Navigation History")
struct ProgressAndHistoryTests {
    @Test("Progress fraction and percentage follow Section 2.2 exactly")
    func testProgressFormulas() {
        // page 0, offset 0 of 100 -> 0%
        #expect(ReadingProgress.computeFraction(pageIndex: 0, offsetInPage: 0.0, pageCount: 100) == 0.0)
        #expect(ReadingProgress.displayPercentage(pageIndex: 0, offsetInPage: 0.0, pageCount: 100) == 0)

        // page 36, offset 0.6 of 100 -> 0.366 -> 37%
        let f = ReadingProgress.computeFraction(pageIndex: 36, offsetInPage: 0.6, pageCount: 100)
        #expect(abs(f - 0.366) < 1e-9)
        #expect(ReadingProgress.displayPercentage(pageIndex: 36, offsetInPage: 0.6, pageCount: 100) == 37)

        // Last page displayed -> 100% and finished
        #expect(ReadingProgress.displayPercentage(pageIndex: 99, offsetInPage: 0.0, pageCount: 100) == 100)
        #expect(ReadingProgress.isFinished(pageIndex: 99, fraction: 0.99, pageCount: 100))

        // Fraction >= 0.995 -> finished
        #expect(ReadingProgress.isFinished(pageIndex: 98, fraction: 0.995, pageCount: 100))
        #expect(!ReadingProgress.isFinished(pageIndex: 98, fraction: 0.994, pageCount: 100))
    }

    @Test("NavigationHistory jump rules and 100-item depth limit (Section 2.5)")
    func testNavigationHistory() {
        var history = NavigationHistory()
        #expect(!history.canGoBack)
        #expect(!history.canGoForward)

        // Jump from page 5 -> page 20, then 20 -> 50
        history.recordJump(from: HistoryLocation(pageIndex: 5, offsetInPage: 0.2))
        history.recordJump(from: HistoryLocation(pageIndex: 20, offsetInPage: 0.0))
        #expect(history.canGoBack)
        #expect(!history.canGoForward)

        // Go back from 50 -> 20
        let back1 = history.goBack(from: HistoryLocation(pageIndex: 50, offsetInPage: 0.5))
        #expect(back1 == HistoryLocation(pageIndex: 20, offsetInPage: 0.0))
        #expect(history.canGoForward)

        // Go back from 20 -> 5
        let back2 = history.goBack(from: HistoryLocation(pageIndex: 20, offsetInPage: 0.0))
        #expect(back2 == HistoryLocation(pageIndex: 5, offsetInPage: 0.2))
        #expect(!history.canGoBack)

        // Go forward from 5 -> 20
        let fwd1 = history.goForward(from: HistoryLocation(pageIndex: 5, offsetInPage: 0.2))
        #expect(fwd1 == HistoryLocation(pageIndex: 20, offsetInPage: 0.0))

        // New jump clears forward stack
        history.recordJump(from: HistoryLocation(pageIndex: 20, offsetInPage: 0.0))
        #expect(!history.canGoForward)

        // Depth limit 100
        history.clear()
        for i in 0..<150 {
            history.recordJump(from: HistoryLocation(pageIndex: i))
        }
        #expect(history.backStack.count == 100)
        #expect(history.backStack.first?.pageIndex == 50)
        #expect(history.backStack.last?.pageIndex == 149)
    }

    @Test("ZoomSteps stepping and clamping (Section 2.3.2)")
    func testZoomSteps() {
        #expect(ZoomSteps.nextZoomIn(from: 1.0) == 1.1)
        #expect(ZoomSteps.nextZoomOut(from: 1.0) == 0.9)
        #expect(ZoomSteps.nextZoomIn(from: 8.0) == 8.0)
        #expect(ZoomSteps.nextZoomOut(from: 0.1) == 0.1)
        #expect(ZoomSteps.clamp(0.01) == 0.1)
        #expect(ZoomSteps.clamp(12.0) == 8.0)
    }
}
