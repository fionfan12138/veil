import SwiftUI
import UniformTypeIdentifiers

/// 自定义节点组编辑器：左右拖拽节点，保存时一次性写入设置。
struct CustomNodeGroupEditor: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private let groupID: UUID?
    private let onSave: (UUID) -> Void

    @State private var name: String
    @State private var memberNodeIDs: [UUID]
    @State private var draggedNodeID: UUID?

    init(group: CustomNodeGroup?, onSave: @escaping (UUID) -> Void) {
        groupID = group?.id
        self.onSave = onSave
        _name = State(initialValue: group?.name ?? "")
        _memberNodeIDs = State(initialValue: group?.nodeIDs ?? [])
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var availableNodes: [ProxyNode] {
        let members = Set(memberNodeIDs)
        return appState.nodes.filter { !members.contains($0.id) }
    }

    private var memberNodes: [ProxyNode] {
        let byID = Dictionary(uniqueKeysWithValues: appState.nodes.map { ($0.id, $0) })
        return memberNodeIDs.compactMap { byID[$0] }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            HStack(alignment: .top, spacing: 14) {
                lane(
                    title: "可用节点",
                    symbol: "tray.full",
                    nodes: availableNodes,
                    destination: .available
                )
                lane(
                    title: "组内节点",
                    symbol: "folder",
                    nodes: memberNodes,
                    destination: .members
                )
            }
            .padding(18)

            Divider()
            footer
        }
        .frame(minWidth: 700, idealWidth: 760, minHeight: 500, idealHeight: 540)
        .onDrop(of: [UTType.text], delegate: CustomGroupPageDropDelegate(
            draggedNodeID: $draggedNodeID
        ))
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text(groupID == nil ? "新建自定义组" : "编辑自定义组")
                .font(.headline)
            TextField("组名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 300)
            Spacer()
        }
        .padding(.horizontal, 18)
        .frame(height: 60)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("取消") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") {
                let savedID = appState.saveCustomNodeGroup(
                    id: groupID,
                    name: trimmedName,
                    nodeIDs: memberNodeIDs
                )
                onSave(savedID)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(trimmedName.isEmpty)
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
    }

    private func lane(
        title: String,
        symbol: String,
        nodes: [ProxyNode],
        destination: CustomGroupLane
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundColor(destination == .members ? .accentColor : .secondary)
                Text(title)
                    .font(.headline)
                Text("\(nodes.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 46)

            Divider()

            ScrollView {
                LazyVStack(spacing: 8) {
                    if nodes.isEmpty {
                        emptyLane(destination)
                    } else {
                        ForEach(nodes) { node in
                            nodeRow(node, destination: destination)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
            .onDrop(of: [UTType.text], delegate: CustomGroupLaneDropDelegate(
                destination: destination,
                draggedNodeID: $draggedNodeID,
                onMove: moveNode
            ))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.035))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func nodeRow(_ node: ProxyNode, destination: CustomGroupLane) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text(node.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                Text(node.type.displayName)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(Color.primary.opacity(0.045))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .opacity(draggedNodeID == node.id ? 0.35 : 1)
        .onDrag {
            draggedNodeID = node.id
            return NSItemProvider(object: node.id.uuidString as NSString)
        } preview: {
            dragPreview(node)
        }
        .help(destination == .members ? "拖到左侧移出组" : "拖到右侧加入组")
        .contextMenu {
            Button(destination == .members ? "移出组" : "添加到组") {
                moveNode(node.id, to: destination == .members ? .available : .members)
            }
        }
    }

    private func emptyLane(_ destination: CustomGroupLane) -> some View {
        VStack(spacing: 10) {
            Image(systemName: destination == .members ? "folder" : "tray")
                .font(.system(size: 26))
                .foregroundColor(.secondary)
            Text(destination == .members ? "组内暂无节点" : "暂无可用节点")
                .font(.callout.weight(.medium))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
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
        .frame(width: 280, height: 54)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.22), radius: 10, y: 5)
    }

    private func moveNode(_ nodeID: UUID, to destination: CustomGroupLane) {
        switch destination {
        case .available:
            memberNodeIDs.removeAll { $0 == nodeID }
        case .members:
            guard !memberNodeIDs.contains(nodeID), appState.nodes.contains(where: { $0.id == nodeID }) else {
                return
            }
            memberNodeIDs.append(nodeID)
        }
    }
}

private enum CustomGroupLane: Equatable {
    case available
    case members
}

private struct CustomGroupLaneDropDelegate: DropDelegate {
    let destination: CustomGroupLane
    @Binding var draggedNodeID: UUID?
    let onMove: (UUID, CustomGroupLane) -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedNodeID else { return }
        onMove(draggedNodeID, destination)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedNodeID = nil
        return true
    }
}

private struct CustomGroupPageDropDelegate: DropDelegate {
    @Binding var draggedNodeID: UUID?

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedNodeID = nil
        return true
    }
}
