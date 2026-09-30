import SwiftUI
import UniformTypeIdentifiers

/// 链式代理：两栏分别维护线路机与落地机顺序，每栏顶部节点组成实际链路。
struct ChainProxyView: View {
    @EnvironmentObject private var appState: AppState
    @State private var draggedNodeID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if appState.nodes.isEmpty {
                emptyState
            } else {
                HStack(alignment: .top, spacing: 16) {
                    lane(
                        title: "线路机",
                        symbol: "arrow.up.right",
                        column: .entry,
                        nodes: appState.chainEntryNodes
                    )
                    lane(
                        title: "落地机",
                        symbol: "arrow.down.right",
                        column: .exit,
                        nodes: appState.chainExitNodes
                    )
                }
                .padding(20)
                .opacity(appState.settings.chainProxyEnabled ? 1 : 0.48)
                .saturation(appState.settings.chainProxyEnabled ? 1 : 0)
                .allowsHitTesting(appState.settings.chainProxyEnabled)
                .animation(.easeInOut(duration: 0.18), value: appState.settings.chainProxyEnabled)
            }
        }
        .onDrop(of: [UTType.text], delegate: ChainPageDropDelegate(
            draggedNodeID: $draggedNodeID,
            onDropFinished: appState.finishChainNodeDrag
        ))
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("链式代理")
                    .font(.title2.bold())
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(statusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            Toggle("启用", isOn: Binding(
                get: { appState.settings.chainProxyEnabled },
                set: { appState.setChainProxyEnabled($0) }
            ))
            .toggleStyle(.switch)
        }
        .padding(20)
    }

    private var statusText: String {
        if !appState.settings.chainProxyEnabled { return "未启用" }
        if appState.isChainProxyOperational { return "本机 → 线路机 → 落地机" }
        if appState.chainEntryNodes.isEmpty { return "等待选择线路机" }
        return "等待选择落地机"
    }

    private var statusColor: Color {
        guard appState.settings.chainProxyEnabled else { return .secondary }
        return appState.isChainProxyOperational ? .green : .orange
    }

    private func lane(
        title: String,
        symbol: String,
        column: ChainProxyColumn,
        nodes: [ProxyNode]
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.accentColor)
                Text(title)
                    .font(.headline)
                Text("\(nodes.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                Spacer()
                if let first = nodes.first {
                    Text(first.name)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 120, alignment: .trailing)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 46)

            Divider()

            ScrollView {
                LazyVStack(spacing: 10) {
                    if nodes.isEmpty {
                        emptyDropTarget(column: column)
                    } else {
                        ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                            chainNodeRow(node, isActive: index == 0, column: column)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .animation(.spring(response: 0.3, dampingFraction: 0.78), value: nodes.map(\.id))
            }
            .contentShape(Rectangle())
            .onDrop(of: [UTType.text], delegate: ChainLaneDropDelegate(
                column: column,
                draggedNodeID: $draggedNodeID,
                onMove: { nodeID in
                    let ids = column == .entry
                        ? appState.settings.chainEntryNodeIDs
                        : appState.settings.chainExitNodeIDs
                    guard !ids.contains(nodeID) else { return }
                    appState.moveChainNode(nodeID, to: column, adjacentTo: nil)
                },
                onDropFinished: appState.finishChainNodeDrag
            ))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.035))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func chainNodeRow(
        _ node: ProxyNode,
        isActive: Bool,
        column: ChainProxyColumn
    ) -> some View {
        let isDragging = draggedNodeID == node.id
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 4) {
                Text(node.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                Text(node.type.displayName)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 6)
            if isActive {
                Label(
                    appState.isChainProxyOperational ? "生效" : "首选",
                    systemImage: appState.isChainProxyOperational ? "bolt.fill" : "pin.fill"
                )
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .labelStyle(.titleAndIcon)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(isActive ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.045))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isActive ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.10),
                    lineWidth: isActive ? 1.5 : 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(isDragging ? 0.25 : 1)
        .scaleEffect(isDragging ? 0.97 : 1)
        .onDrag {
            appState.beginChainNodeDrag()
            withAnimation(.spring(response: 0.2, dampingFraction: 0.8)) {
                draggedNodeID = node.id
            }
            return NSItemProvider(object: node.id.uuidString as NSString)
        } preview: {
            dragPreview(node)
        }
        .onDrop(of: [UTType.text], delegate: ChainNodeDropDelegate(
            targetID: node.id,
            column: column,
            draggedNodeID: $draggedNodeID,
            onMove: { nodeID, targetID in
                appState.moveChainNode(nodeID, to: column, adjacentTo: targetID)
            },
            onDropFinished: appState.finishChainNodeDrag
        ))
        .help("拖动以调整链路顺序")
    }

    private func emptyDropTarget(column: ChainProxyColumn) -> some View {
        VStack(spacing: 10) {
            Image(systemName: column == .entry ? "arrow.left.to.line" : "arrow.right.to.line")
                .font(.system(size: 22))
                .foregroundColor(.secondary)
            Text(column == .entry ? "拖入线路机" : "拖入落地机")
                .font(.callout.weight(.medium))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .background(Color.primary.opacity(0.025))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
        )
        .contentShape(Rectangle())
    }

    private func dragPreview(_ node: ProxyNode) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .foregroundColor(.secondary)
            Text(node.name)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(1)
            Spacer()
            ProtocolBadge(type: node.type)
        }
        .padding(.horizontal, 12)
        .frame(width: 280, height: 58)
        .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.25), radius: 10, y: 5)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("暂无节点")
                .font(.title3.weight(.medium))
            Text("添加订阅后即可配置链式代理")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ChainNodeDropDelegate: DropDelegate {
    let targetID: UUID
    let column: ChainProxyColumn
    @Binding var draggedNodeID: UUID?
    let onMove: (UUID, UUID) -> Void
    let onDropFinished: () -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedNodeID, draggedNodeID != targetID else { return }
        onMove(draggedNodeID, targetID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
            draggedNodeID = nil
        }
        onDropFinished()
        return true
    }
}

private struct ChainLaneDropDelegate: DropDelegate {
    let column: ChainProxyColumn
    @Binding var draggedNodeID: UUID?
    let onMove: (UUID) -> Void
    let onDropFinished: () -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedNodeID else { return }
        onMove(draggedNodeID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
            draggedNodeID = nil
        }
        onDropFinished()
        return true
    }
}

/// 松手落在页头或两栏间隙时也结束拖拽，避免节点停留在半透明占位状态。
private struct ChainPageDropDelegate: DropDelegate {
    @Binding var draggedNodeID: UUID?
    let onDropFinished: () -> Void

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
            draggedNodeID = nil
        }
        onDropFinished()
        return true
    }
}
