import SwiftUI

/// Section 2.5: Expandable Table of Contents (PDF Outline) sidebar highlighting the current chapter.
struct OutlineView: View {
    @ObservedObject var controller: ReaderController

    var body: some View {
        if controller.outlineNodes.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "list.bullet.indent")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("This book has no table of contents")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let currentId = activeOutlineNodeId(in: controller.outlineNodes, currentPage: controller.currentPageIndex)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(controller.outlineNodes) { node in
                        OutlineRowView(
                            node: node,
                            depth: 0,
                            activeNodeId: currentId,
                            pageLabelFor: { controller.pageLabel(for: $0) },
                            onSelect: { controller.jumpToOutlineNode($0) }
                        )
                    }
                }
                .padding(8)
            }
        }
    }

    private func activeOutlineNodeId(in nodes: [OutlineNode], currentPage: Int) -> String? {
        var bestId: String?
        func walk(_ list: [OutlineNode]) {
            for node in list {
                if let p = node.pageIndex, p <= currentPage {
                    bestId = node.id
                }
                if !node.children.isEmpty {
                    walk(node.children)
                }
            }
        }
        walk(nodes)
        return bestId
    }
}

private struct OutlineRowView: View {
    let node: OutlineNode
    let depth: Int
    let activeNodeId: String?
    let pageLabelFor: (Int) -> String
    let onSelect: (OutlineNode) -> Void

    @State private var isExpanded: Bool = true

    var body: some View {
        let isActive = (node.id == activeNodeId)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if !node.children.isEmpty {
                    Button {
                        isExpanded.toggle()
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                } else {
                    Spacer().frame(width: 14)
                }

                Button {
                    onSelect(node)
                } label: {
                    HStack(spacing: 6) {
                        Text(node.title)
                            .font(.callout)
                            .fontWeight(isActive ? .semibold : .regular)
                            .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        if let pageIdx = node.pageIndex {
                            Text(pageLabelFor(pageIdx))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(isActive ? Color.accentColor.opacity(0.14) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, CGFloat(depth) * 14)

            if isExpanded && !node.children.isEmpty {
                ForEach(node.children) { child in
                    OutlineRowView(
                        node: child,
                        depth: depth + 1,
                        activeNodeId: activeNodeId,
                        pageLabelFor: pageLabelFor,
                        onSelect: onSelect
                    )
                }
            }
        }
    }
}
