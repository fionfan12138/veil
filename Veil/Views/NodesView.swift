import SwiftUI
import Foundation
import UniformTypeIdentifiers
import AppKit

private enum NodeListFilter: Equatable {
    case all
    case subscription(UUID)
    case customGroup(UUID)
}

private enum NodeFilterScrollID: Hashable {
    case subscription(UUID)
    case customGroup(UUID)
}

private struct NodeFilterPositionKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]

    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// 节点与订阅统一管理页：上方订阅，下方节点卡片。
struct NodesView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedFilter: NodeListFilter = .all
    /// 当前正在拖拽排序的节点卡片（nil = 未在拖拽）
    @State private var draggedNode: ProxyNode?
    @State private var showingAddSubscription = false
    @State private var pendingDeleteSubscription: Subscription?
    @State private var showingDeleteSubscriptionConfirm = false
    @State private var showingCustomGroupEditor = false
    @State private var customGroupBeingEdited: CustomNodeGroup?
    @State private var pendingDeleteCustomGroup: CustomNodeGroup?
    @State private var showingDeleteCustomGroupConfirm = false
    @State private var filterScrollIndex = 0

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }

    /// 按订阅或自定义组过滤节点。
    private var filteredNodes: [ProxyNode] {
        switch selectedFilter {
        case .all:
            return appState.nodes
        case .subscription(let subscriptionID):
            return appState.nodes.filter { $0.subscriptionID == subscriptionID }
        case .customGroup(let groupID):
            return appState.nodes(inCustomGroup: groupID)
        }
    }

    private var selectedFilterName: String {
        switch selectedFilter {
        case .all:
            return "全部节点"
        case .subscription(let subscriptionID):
            return appState.subscriptions.first(where: { $0.id == subscriptionID })?.name ?? "全部节点"
        case .customGroup(let groupID):
            return appState.settings.customNodeGroups.first(where: { $0.id == groupID })?.name ?? "全部节点"
        }
    }

    private var filterScrollIDs: [NodeFilterScrollID] {
        appState.subscriptions.map { .subscription($0.id) }
            + appState.settings.customNodeGroups.map { .customGroup($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    subscriptionFilterBanner
                    Divider()
                    nodesSection
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
        }
        // 合并后 ⌘R 统一更新订阅；节点测速保留在页头 WiFi 按钮。
        .background {
            VStack {
                Button("") { Task { await appState.refreshAllSubscriptions() } }
                    .keyboardShortcut("r", modifiers: .command)
                Button("") { importSubscriptionFromPasteboard() }
                    .keyboardShortcut("v", modifiers: .command)
                    .disabled(showingAddSubscription || showingCustomGroupEditor)
            }
            .hidden()
        }
        .sheet(isPresented: $showingAddSubscription) {
            AddSubscriptionSheet { name, url in
                let subscription = appState.addSubscription(name: name, url: url)
                Task { await appState.refreshSubscription(subscription) }
            }
        }
        .sheet(isPresented: $showingCustomGroupEditor) {
            CustomNodeGroupEditor(group: customGroupBeingEdited) { savedGroupID in
                selectedFilter = .customGroup(savedGroupID)
            }
        }
        .alert(
            "删除订阅",
            isPresented: $showingDeleteSubscriptionConfirm,
            presenting: pendingDeleteSubscription
        ) { subscription in
            Button("删除", role: .destructive) {
                if selectedFilter == .subscription(subscription.id) {
                    selectedFilter = .all
                }
                appState.deleteSubscription(subscription)
            }
            Button("取消", role: .cancel) {}
        } message: { subscription in
            Text("确定删除「\(subscription.name)」吗？此操作不可撤销。")
        }
        .alert(
            "删除自定义组",
            isPresented: $showingDeleteCustomGroupConfirm,
            presenting: pendingDeleteCustomGroup
        ) { group in
            Button("删除", role: .destructive) {
                if selectedFilter == .customGroup(group.id) {
                    selectedFilter = .all
                }
                appState.deleteCustomNodeGroup(group.id)
            }
            Button("取消", role: .cancel) {}
        } message: { group in
            Text("确定删除「\(group.name)」吗？组内节点本身不会被删除。")
        }
        // 兜底放置区：松手在卡片之间的空隙/页头等任意位置也能结束拖拽（归位 + 落盘），
        // 否则只有落在某张卡片正上方才会触发归位，卡片会卡在「空槽」状态像消失了一样
        .onDrop(of: [UTType.text], delegate: NodesPageDropDelegate(
            draggedNode: $draggedNode,
            onDropFinished: { appState.persistNodeOrder() }
        ))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("节点").font(.title2.bold())
            Spacer()
            Menu {
                Button {
                    showingAddSubscription = true
                } label: {
                    Label("添加订阅", systemImage: "link.badge.plus")
                }
                Button {
                    presentCustomGroupEditor(nil)
                } label: {
                    Label("新建自定义组", systemImage: "folder.badge.plus")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 32, height: 32)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("添加")
            Button {
                Task { await appState.refreshAllSubscriptions() }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 32, height: 32)
                    .rotationEffect(.degrees(appState.isRefreshingAllSubscriptions ? 360 : 0))
                    .animation(
                        appState.isRefreshingAllSubscriptions
                            ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default,
                        value: appState.isRefreshingAllSubscriptions
                    )
            }
            .buttonStyle(.borderless)
            .help("更新全部订阅")
            .disabled(appState.isRefreshingAllSubscriptions || appState.subscriptions.isEmpty)
            Button {
                Task { await appState.testAllNodes() }
            } label: {
                if appState.isTestingAllNodes {
                    ActivityIndicator()
                        .frame(width: 32, height: 32)
                } else {
                    Image(systemName: "wifi")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 32, height: 32)
                }
            }
            .buttonStyle(.borderless)
            .help("全部测速")
            .disabled(appState.isTestingAllNodes || appState.nodes.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// 订阅既是节点来源，也是节点分组。使用固定高度横向筛选带，避免展开卡片造成布局跳动。
    private var subscriptionFilterBanner: some View {
        HStack(spacing: 10) {
            allNodesFilterCard

            ScrollViewReader { proxy in
                HStack(spacing: 6) {
                    filterScrollButton(
                        systemName: "chevron.left",
                        help: "向左滚动分组",
                        isDisabled: filterScrollIDs.isEmpty || filterScrollIndex <= 0
                    ) {
                        scrollFilters(by: -1, using: proxy)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(appState.subscriptions.enumerated()), id: \.element.id) { index, subscription in
                                subscriptionFilterCard(subscription)
                                    .id(NodeFilterScrollID.subscription(subscription.id))
                                    .background(filterPositionReader(index: index))
                            }
                            ForEach(Array(appState.settings.customNodeGroups.enumerated()), id: \.element.id) { offset, group in
                                customGroupFilterCard(group)
                                    .id(NodeFilterScrollID.customGroup(group.id))
                                    .background(filterPositionReader(
                                        index: appState.subscriptions.count + offset
                                    ))
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .coordinateSpace(name: "node-filter-scroll")
                    .onPreferenceChange(NodeFilterPositionKey.self) { positions in
                        guard let nearest = positions.min(by: { abs($0.value) < abs($1.value) }) else { return }
                        filterScrollIndex = nearest.key
                    }

                    filterScrollButton(
                        systemName: "chevron.right",
                        help: "向右滚动分组",
                        isDisabled: filterScrollIDs.isEmpty || filterScrollIndex >= filterScrollIDs.count - 1
                    ) {
                        scrollFilters(by: 1, using: proxy)
                    }
                }
            }

            subscriptionSettingsMenu
        }
        .frame(height: 46)
    }

    private var nodesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(selectedFilterName)
                    .font(.headline)
                Text("\(filteredNodes.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                Spacer()
            }

            if appState.nodes.isEmpty {
                emptyState
            } else if filteredNodes.isEmpty {
                groupEmptyState
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(filteredNodes) { node in
                        nodeCard(node)
                    }
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.75), value: appState.nodes)
            }
        }
    }

    private var allNodesFilterCard: some View {
        Button {
            selectedFilter = .all
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 13, weight: .medium))
                Text("全部")
                    .font(.system(size: 14, weight: .semibold))
                Text("\(appState.nodes.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .frame(width: 108, height: 42)
            .contentShape(Rectangle())
            .background(filterCardBackground(isSelected: selectedFilter == .all))
        }
        .buttonStyle(.plain)
        .help("显示全部节点")
    }

    private func subscriptionFilterCard(_ subscription: Subscription) -> some View {
        let isSelected = selectedFilter == .subscription(subscription.id)
        let isRefreshing = appState.refreshingSubscriptionIDs.contains(subscription.id)

        return Button {
            selectedFilter = .subscription(subscription.id)
        } label: {
            HStack(spacing: 7) {
                if isRefreshing {
                    ActivityIndicator()
                        .frame(width: 13, height: 13)
                } else {
                    Image(systemName: "link")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                }
                Text(subscription.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Text("\(nodeCount(for: subscription))")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(width: 170, height: 42)
            .contentShape(Rectangle())
            .background(filterCardBackground(isSelected: isSelected))
            .opacity(subscription.enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .help("显示“\(subscription.name)”的节点；右键管理订阅")
        .contextMenu {
            Button {
                Task { await appState.refreshSubscription(subscription) }
            } label: {
                Label("更新订阅", systemImage: "arrow.clockwise")
            }
            .disabled(isRefreshing)

            Button {
                appState.setSubscriptionEnabled(subscription, enabled: !subscription.enabled)
            } label: {
                Label(
                    subscription.enabled ? "停用订阅" : "启用订阅",
                    systemImage: subscription.enabled ? "pause.circle" : "play.circle"
                )
            }

            Divider()

            Button("删除订阅", role: .destructive) {
                pendingDeleteSubscription = subscription
                showingDeleteSubscriptionConfirm = true
            }
        }
    }

    private func customGroupFilterCard(_ group: CustomNodeGroup) -> some View {
        let isSelected = selectedFilter == .customGroup(group.id)
        return Button {
            selectedFilter = .customGroup(group.id)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
                Text(group.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Text("\(appState.nodes(inCustomGroup: group.id).count)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(width: 170, height: 42)
            .contentShape(Rectangle())
            .background(filterCardBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .help("显示“\(group.name)”的节点；右键管理组")
        .contextMenu {
            Button {
                presentCustomGroupEditor(group)
            } label: {
                Label("编辑组", systemImage: "square.and.pencil")
            }
            Divider()
            Button("删除组", role: .destructive) {
                pendingDeleteCustomGroup = group
                showingDeleteCustomGroupConfirm = true
            }
        }
    }

    private func filterCardBackground(isSelected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.11),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
    }

    private func filterScrollButton(
        systemName: String,
        help: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isDisabled)
        .help(help)
    }

    private func filterPositionReader(index: Int) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(
                key: NodeFilterPositionKey.self,
                value: [index: geometry.frame(in: .named("node-filter-scroll")).minX]
            )
        }
    }

    private func scrollFilters(by offset: Int, using proxy: ScrollViewProxy) {
        let ids = filterScrollIDs
        guard !ids.isEmpty else { return }
        let targetIndex = min(max(filterScrollIndex + offset, 0), ids.count - 1)
        filterScrollIndex = targetIndex
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(ids[targetIndex], anchor: .leading)
        }
    }

    private var subscriptionSettingsMenu: some View {
        Menu {
            Button {
                presentCustomGroupEditor(nil)
            } label: {
                Label("新建自定义组", systemImage: "folder.badge.plus")
            }

            Divider()

            Toggle("自动更新订阅", isOn: autoRefreshBinding)
            Menu("更新间隔") {
                ForEach([1, 2, 4, 6, 12, 24], id: \.self) { hours in
                    Button {
                        appState.setAutoRefreshInterval(hours)
                    } label: {
                        if appState.settings.autoRefreshIntervalHours == hours {
                            Label("每 \(hours) 小时", systemImage: "checkmark")
                        } else {
                            Text("每 \(hours) 小时")
                        }
                    }
                }
            }
            .disabled(!appState.settings.autoRefreshSubscriptions)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 34, height: 42)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("订阅设置")
    }

    private var autoRefreshBinding: Binding<Bool> {
        Binding(
            get: { appState.settings.autoRefreshSubscriptions },
            set: { appState.setAutoRefreshSubscriptions($0) }
        )
    }

    private func nodeCount(for subscription: Subscription) -> Int {
        appState.nodes.filter { $0.subscriptionID == subscription.id }.count
    }

    private func presentCustomGroupEditor(_ group: CustomNodeGroup?) {
        customGroupBeingEdited = group
        showingCustomGroupEditor = true
    }

    private func importSubscriptionFromPasteboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        Task { await appState.importSubscriptionIfValid(text) }
    }

    /// 单个节点卡片：整卡可点切换节点（用 onTapGesture，避免外层 Button 与内层测速按钮嵌套冲突，
    /// 否则 macOS 上内层按钮点击会被外层吞掉，测速/切换都失灵）；右上测速按钮单独触发测速。
    private func nodeCard(_ node: ProxyNode) -> some View {
        let isSelected = appState.settings.selectedNodeID == node.id
        let isDragging = draggedNode?.id == node.id
        return VStack(alignment: .leading, spacing: 8) {
            NodeRow(
                node: node,
                delay: appState.nodeDelays[node.id],
                onTest: { Task { await appState.testNode(node) } },
                onRefresh: refreshAction(for: node),
                isRefreshing: isRefreshing(node)
            )
            Divider()
            trafficFooter(for: node)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.12), lineWidth: isSelected ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        // 拖拽中：原位卡片淡化成「空槽」。
        // 开始拖拽时弹簧淡出（withAnimation 在 onDrag 里触发）；放下时无动画立即归位——
        // 跟手预览同一时刻消失，若空槽还要渐入会出现「卡一下」的断层。
        .opacity(isDragging ? 0.25 : 1)
        .scaleEffect(isDragging ? 0.96 : 1)
        .onTapGesture {
            withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
                draggedNode = nil
            }
            appState.selectNode(node.id)
        }
        .onDrag {
            withAnimation(.spring(response: 0.2, dampingFraction: 0.8)) {
                draggedNode = node
            }
            return NSItemProvider(object: node.id.uuidString as NSString)
        } preview: {
            dragPreview(for: node)
        }
        .onDrop(of: [UTType.text], delegate: NodeCardDropDelegate(
            target: node,
            draggedNode: $draggedNode,
            onReorder: { dragged, target in
                appState.moveNode(dragged, adjacentTo: target)
            },
            onDropFinished: {
                appState.persistNodeOrder()
            }
        ))
        .help("拖动卡片可调整顺序")
        .contextMenu {
            Button("测速") { Task { await appState.testNode(node) } }
            Button("删除", role: .destructive) { appState.deleteNode(node) }
        }
    }

    /// 拖拽跟手预览：完整复刻节点卡片（含流量脚注），随光标移动。
    /// 配合原位卡片淡化成空槽，实现「整卡被拿起 → 放下归位」的手感。
    private func dragPreview(for node: ProxyNode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(node.name)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Spacer()
                ProtocolBadge(type: node.type)
                if let delay = appState.nodeDelays[node.id] {
                    Text("\(delay)ms")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
            Divider()
            trafficFooter(for: node)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.3), radius: 12, y: 6)
    }

    /// 卡片底部流量区：有配额 → 剩余进度条；无配额 → 「无限流量」。
    /// 固定「文本行 + 进度条」两行结构，保证所有卡片等高、不割裂。
    @ViewBuilder
    private func trafficFooter(for node: ProxyNode) -> some View {
        let sub = subscription(for: node)
        let name = sub?.name ?? "节点"
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let remaining = sub?.remainingBytes, let total = sub?.totalBytes {
                    Text("剩余 \(bytesText(remaining)) / 共 \(bytesText(total))")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    Text("无限流量")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            TrafficBar(fraction: sub?.remainingFraction)
        }
    }

    private func subscription(for node: ProxyNode) -> Subscription? {
        guard let id = node.subscriptionID else { return nil }
        return appState.subscriptions.first(where: { $0.id == id })
    }

    /// 刷新该节点所属订阅的流量配额（无归属返回 nil，不显示刷新按钮）
    private func refreshAction(for node: ProxyNode) -> (() -> Void)? {
        guard let sub = subscription(for: node) else { return nil }
        return { Task { await appState.refreshSubscription(sub) } }
    }

    /// 该节点所属订阅是否正在刷新（刷新按钮转圈）
    private func isRefreshing(_ node: ProxyNode) -> Bool {
        guard let id = node.subscriptionID else { return false }
        return appState.refreshingSubscriptionIDs.contains(id)
    }

    /// 流量单位换算（二进制）：1 KB = 1024 B、1 MB = 1024²、1 GB = 1024³、1 TB = 1024⁴。
    /// 机场配额以字节返回，后台「1000 GB」= 1000×1024³ 字节；若用 1000 进制会被误显示成 1.07 TB。
    private func bytesText(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        let formatted = value.rounded() == value
            ? String(format: "%.0f", value)
            : String(format: "%.1f", value)
        return "\(formatted) \(units[index])"
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("暂无节点").font(.title3.weight(.medium))
            Text("添加订阅并解析后，节点会显示在这里")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 选中分组下没有节点（如订阅刚删除）时的兜底提示
    private var groupEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("该分组暂无节点").font(.title3.weight(.medium))
            Text("切换到「全部」查看所有节点")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 添加订阅弹窗只由节点页使用，和合并后的订阅入口放在同一处维护。
private struct AddSubscriptionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAdd: (String, String) -> Void

    @State private var name = ""
    @State private var url = ""

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedURL: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加订阅").font(.headline)
            TextField("名称", text: $name)
                .textFieldStyle(.roundedBorder)
            TextField("订阅链接（URL）", text: $url)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("添加") {
                    onAdd(trimmedName, trimmedURL)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty || trimmedURL.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

/// 节点卡片拖拽排序代理：悬停到目标卡片即把拖拽的卡片移到其旁边（dropEntered 连调实现实时排序）
private struct NodeCardDropDelegate: DropDelegate {
    let target: ProxyNode
    @Binding var draggedNode: ProxyNode?
    let onReorder: (ProxyNode, ProxyNode) -> Void
    let onDropFinished: () -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggedNode, dragged.id != target.id else { return }
        onReorder(dragged, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        // 快速回弹归位（0.15s：既有「放下的落地感」，又不会出现预览消失后的断层）；顺序只在放下时落盘一次
        withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
            draggedNode = nil
        }
        onDropFinished()
        return true
    }
}

/// 纯 SwiftUI 转圈指示器（替代 AppKit ProgressView 转圈）。
/// AppKit 进度控件在按钮 label / 拖拽预览渲染等上下文里会被钉死 min==max 的尺寸提案，
/// 触发「NSAppKitProgressView max length 不满足 min<=max」警告；自绘实现从根上规避。
private struct ActivityIndicator: View {
    @State private var isRotating = false

    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(isRotating ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: isRotating)
            .frame(width: 13, height: 13)
            .onAppear { isRotating = true }
    }
}

/// 纯 SwiftUI 流量进度条（替代 AppKit ProgressView 线性条）。
/// 有配额：轨道 + accent 填充（占比）；nil = 无限流量：满格中性色。
private struct TrafficBar: View {
    /// 剩余占比 0~1；nil = 无限流量
    let fraction: Double?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                if let fraction = fraction {
                    let clamped = min(1, max(0, fraction))
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: geo.size.width * CGFloat(clamped))
                } else {
                    Capsule().fill(Color.secondary.opacity(0.5))
                }
            }
        }
        .frame(height: 5)
    }
}

/// 整页兜底放置代理：松手落在卡片之间的空隙/页头等处时结束拖拽（不换位，只归位 + 落盘）
private struct NodesPageDropDelegate: DropDelegate {
    @Binding var draggedNode: ProxyNode?
    let onDropFinished: () -> Void

    func dropEntered(info: DropInfo) {}

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
            draggedNode = nil
        }
        onDropFinished()
        return true
    }
}
