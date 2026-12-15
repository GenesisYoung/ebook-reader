import CoreGraphics
import Foundation

/// Pure geometry helpers for highlight overlap detection, containment checks, geometric per-line union,
/// and transitive overlap clustering (Part 4.2 & 4.4 of the annotation dedupe spec).
public enum HighlightOverlap {
    /// Minimum horizontal overlap in PDF points required to consider two same-line quads overlapping.
    public static let minHorizontalOverlapPt: CGFloat = 1.0
    /// Minimum vertical overlap fraction (of the smaller rect height) to treat two quads as on the same line.
    public static let minVerticalOverlapFraction: CGFloat = 0.50

    /// Returns `true` if two same-page line rects share the same line (vertical overlap >= 50% of smaller height).
    public static func isSameLine(_ a: CGRect, _ b: CGRect) -> Bool {
        let minH = min(a.height, b.height)
        guard minH > 0 else { return false }
        let vOverlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return vOverlap >= minH * minVerticalOverlapFraction
    }

    /// Returns `true` if two quads overlap on the same line (vertical overlap >= 50% of smaller height
    /// and horizontal overlap > 1.0 pt). Touching/adjacent quads (gap >= 0 or overlap <= 1.0 pt) return `false`.
    public static func rectsOverlap(_ a: CGRect, _ b: CGRect) -> Bool {
        guard isSameLine(a, b) else { return false }
        let hOverlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        return hOverlap > minHorizontalOverlapPt
    }

    /// Returns `true` if any quad in `a` overlaps any quad in `b`.
    public static func overlaps(_ a: [Quad], _ b: [Quad]) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        let rectsA = a.map(\.boundingRect)
        let rectsB = b.map(\.boundingRect)
        for ra in rectsA {
            for rb in rectsB {
                if rectsOverlap(ra, rb) {
                    return true
                }
            }
        }
        return false
    }

    /// Returns `true` if `candidate` is fully contained within the union of `existing` quad sets
    /// (every line rect of `candidate` is horizontally covered within `tolerancePt` by same-line rects in `existing`).
    public static func isContained(
        _ candidate: [Quad],
        in existing: [[Quad]],
        tolerancePt: CGFloat = 1.0
    ) -> Bool {
        guard !candidate.isEmpty else { return false }
        let existingRects = existing.flatMap { $0.map(\.boundingRect) }
        guard !existingRects.isEmpty else { return false }

        for rc in candidate.map(\.boundingRect) {
            let sameLine = existingRects
                .filter { isSameLine(rc, $0) }
                .sorted { $0.minX < $1.minX }
            guard !sameLine.isEmpty else { return false }

            // Coalesce overlapping/touching intervals on this line
            var intervals: [(minX: CGFloat, maxX: CGFloat)] = []
            for r in sameLine {
                if let last = intervals.last, r.minX <= last.maxX + tolerancePt {
                    intervals[intervals.count - 1].maxX = max(last.maxX, r.maxX)
                } else {
                    intervals.append((r.minX, r.maxX))
                }
            }

            let covered = intervals.contains { interval in
                rc.minX >= interval.minX - tolerancePt && rc.maxX <= interval.maxX + tolerancePt
            }
            if !covered {
                return false
            }
        }
        return true
    }

    /// Computes a clean per-line geometric union of multiple quad sets (fallback when PDFKit text selection
    /// reconstruction is unavailable, e.g., scanned pages).
    public static func geometricUnion(_ quadSets: [[Quad]], horizontalMergeGapPt: CGFloat = 2.0) -> [Quad] {
        let allRects = quadSets.flatMap { $0.map(\.boundingRect) }.filter { !$0.isNull && !$0.isEmpty }
        guard !allRects.isEmpty else { return [] }

        // Group into lines using same-line vertical overlap
        var lines: [[CGRect]] = []
        let sortedByY = allRects.sorted { $0.midY > $1.midY }
        for r in sortedByY {
            if let idx = lines.firstIndex(where: { line in
                line.contains { isSameLine($0, r) }
            }) {
                lines[idx].append(r)
            } else {
                lines.append([r])
            }
        }

        // Merge overlapping/touching horizontal spans within each line
        var merged: [CGRect] = []
        for line in lines {
            let sortedByX = line.sorted { $0.minX < $1.minX }
            var current = sortedByX[0]
            for next in sortedByX.dropFirst() {
                if next.minX <= current.maxX + horizontalMergeGapPt {
                    current = current.union(next)
                } else {
                    merged.append(current)
                    current = next
                }
            }
            merged.append(current)
        }

        merged.sort { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 2.0 {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }
        return merged.map { Quad(rect: $0).roundedTo3Decimals() }
    }

    /// Transitively clusters active highlights on the same page by `overlaps(_:_:)`.
    /// Each cluster is ordered by `(createdAt asc, id asc)` so `cluster.first` is always the oldest survivor.
    public static func clusterOverlapping(_ highlights: [Highlight]) -> [[Highlight]] {
        let active = highlights
            .filter { $0.deletedAt == nil && !$0.quads.isEmpty }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        guard !active.isEmpty else { return [] }

        var visited = [Bool](repeating: false, count: active.count)
        var clusters: [[Highlight]] = []

        for i in 0..<active.count where !visited[i] {
            var queue: [Int] = [i]
            visited[i] = true
            var indices: [Int] = []
            while !queue.isEmpty {
                let cur = queue.removeFirst()
                indices.append(cur)
                for j in 0..<active.count where !visited[j] {
                    if active[cur].pageIndex == active[j].pageIndex
                        && overlaps(active[cur].quads, active[j].quads) {
                        visited[j] = true
                        queue.append(j)
                    }
                }
            }
            let cluster = indices
                .map { active[$0] }
                .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            clusters.append(cluster)
        }

        return clusters
    }
}
