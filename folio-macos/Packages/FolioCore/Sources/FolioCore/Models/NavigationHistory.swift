import Foundation

public struct HistoryLocation: Equatable, Hashable, Sendable {
    public var pageIndex: Int
    public var offsetInPage: Double

    public init(pageIndex: Int, offsetInPage: Double = 0.0) {
        self.pageIndex = max(0, pageIndex)
        self.offsetInPage = ReadingProgress.clampOffset(offsetInPage)
    }
}

/// Section 2.5: In-memory per-book back/forward navigation stack.
/// - Push pre-jump location on: TOC jump, go to page, thumbnail click, internal link,
///   search result jump, annotation jump, Home/End jumps.
/// - Ordinary page turns / scrolling are NOT pushed.
/// - Stack depth limit is 100.
public struct NavigationHistory: Equatable, Sendable {
    public static let maxDepth = 100

    public private(set) var backStack: [HistoryLocation] = []
    public private(set) var forwardStack: [HistoryLocation] = []

    public init() {}

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }

    /// Records a jump by pushing the pre-jump location onto the back stack and clearing forward stack.
    public mutating func recordJump(from origin: HistoryLocation) {
        if let last = backStack.last, last == origin {
            forwardStack.removeAll()
            return
        }
        backStack.append(origin)
        if backStack.count > Self.maxDepth {
            backStack.removeFirst(backStack.count - Self.maxDepth)
        }
        forwardStack.removeAll()
    }

    /// Goes back, pushing `current` onto the forward stack and returning the destination.
    public mutating func goBack(from current: HistoryLocation) -> HistoryLocation? {
        guard let dest = backStack.popLast() else { return nil }
        forwardStack.append(current)
        if forwardStack.count > Self.maxDepth {
            forwardStack.removeFirst(forwardStack.count - Self.maxDepth)
        }
        return dest
    }

    /// Goes forward, pushing `current` onto the back stack and returning the destination.
    public mutating func goForward(from current: HistoryLocation) -> HistoryLocation? {
        guard let dest = forwardStack.popLast() else { return nil }
        backStack.append(current)
        if backStack.count > Self.maxDepth {
            backStack.removeFirst(backStack.count - Self.maxDepth)
        }
        return dest
    }

    public mutating func clear() {
        backStack.removeAll()
        forwardStack.removeAll()
    }
}
