import SwiftUI
import AppKit

private enum NearbySyncMode: String, CaseIterable {
    case send = "发送"
    case receive = "接收"
}

private struct LockedConfigurationImport: Identifiable {
    let id = UUID()
    let data: Data
    let sourceName: String
}

private struct PendingConfigurationImport: Identifiable {
    let id = UUID()
    let payload: VeilConfigurationPayload
    let sourceName: String
    let defaultMode: ConfigurationImportMode

    init(
        payload: VeilConfigurationPayload,
        sourceName: String,
        defaultMode: ConfigurationImportMode = .add
    ) {
        self.payload = payload
        self.sourceName = sourceName
        self.defaultMode = defaultMode
    }
}

private enum ConfigurationImportSheet: Identifiable {
    case unlock(LockedConfigurationImport)
    case preview(PendingConfigurationImport)

    var id: UUID {
        switch self {
        case .unlock(let item): return item.id
        case .preview(let item): return item.id
        }
    }
}

/// `.veil` 文件迁移与附近 Mac 直传。
struct SyncView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var nearby = NearbySyncService()

    @State private var nearbyMode: NearbySyncMode = .send
    @State private var exportPassword = ""
    @State private var exportPasswordConfirmation = ""
    @AppStorage("com.veil.nearbySyncDeviceName") private var nearbyDeviceName = ""
    @State private var importSheet: ConfigurationImportSheet?
    @State private var isImporting = false
    @State private var operationStatus = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    snapshotPanel
                    filePanel
                    nearbyPanel
                }
                .padding(20)
            }
        }
        .sheet(item: $importSheet) { sheet in
            switch sheet {
            case .unlock(let locked):
                UnlockVeilConfigurationSheet(sourceName: locked.sourceName) { password in
                    let payload = try appState.decodeConfigurationData(locked.data, password: password)
                    importSheet = .preview(PendingConfigurationImport(
                        payload: payload,
                        sourceName: locked.sourceName
                    ))
                } onCancel: {
                    importSheet = nil
                }
            case .preview(let pending):
                ConfigurationImportPreviewSheet(
                    pending: pending,
                    isImporting: isImporting,
                    onCancel: { importSheet = nil },
                    onImport: { mode in importConfiguration(pending.payload, mode: mode) }
                )
            }
        }
        .alert(
            "接收配置",
            isPresented: Binding(
                get: { nearby.pendingInvitation != nil },
                set: { _ in }
            )
        ) {
            Button("拒绝", role: .cancel) { nearby.rejectInvitation() }
            Button("允许") { nearby.acceptInvitation() }
        } message: {
            if let invitation = nearby.pendingInvitation {
                Text("来自“\(invitation.peerName)”\n确认码：\(invitation.verificationCode)")
            }
        }
        .alert(
            "同步失败",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "未知错误")
        }
        .onChange(of: nearbyMode) { _ in
            nearby.stop()
        }
        .onChange(of: nearby.receivedConfiguration?.id) { _ in
            guard let received = nearby.receivedConfiguration else { return }
            stageConfiguration(received.data, sourceName: received.peerName)
            nearby.clearReceivedConfiguration()
        }
        .onChange(of: appState.pendingConfigurationImportURL) { _ in
            processPendingExternalFile()
        }
        .onAppear {
            processPendingExternalFile()
        }
        .onDisappear {
            nearby.stop()
        }
    }

    private var header: some View {
        HStack {
            Text("同步").font(.title2.bold())
            Spacer()
            if !operationStatus.isEmpty {
                Text(operationStatus)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var snapshotPanel: some View {
        panel {
            HStack(spacing: 0) {
                snapshotMetric(value: "\(appState.subscriptions.count)", title: "订阅", icon: "link")
                Divider().frame(height: 38)
                snapshotMetric(value: "\(appState.nodes.count)", title: "节点", icon: "globe")
                Divider().frame(height: 38)
                snapshotMetric(
                    value: "\(appState.settings.customNodeGroups.count)",
                    title: "自定义组",
                    icon: "folder"
                )
                Divider().frame(height: 38)
                snapshotMetric(
                    value: "\(appState.settings.customRules.count)",
                    title: "规则",
                    icon: "list.bullet"
                )
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var filePanel: some View {
        panel {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("配置文件", systemImage: "doc.badge.gearshape")
                        .font(.headline)
                    Spacer()
                    Button {
                        importFromFile()
                    } label: {
                        Label("导入 .veil", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        exportToFile()
                    } label: {
                        Label("导出 .veil", systemImage: "square.and.arrow.up")
                    }
                    .disabled(!exportPasswordIsValid)
                }

                Divider()

                HStack(spacing: 10) {
                    SecureField("密码（留空则不加密）", text: $exportPassword)
                        .textFieldStyle(.roundedBorder)
                    SecureField("确认密码", text: $exportPasswordConfirmation)
                        .textFieldStyle(.roundedBorder)
                }
                if passwordWasEntered, exportPassword != exportPasswordConfirmation {
                    Label("两次输入的密码不一致", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundColor(.orange)
                }

                if let backupDate = appState.lastImportBackupDate {
                    Divider()
                    HStack {
                        Label("导入前备份", systemImage: "clock.arrow.circlepath")
                            .foregroundColor(.secondary)
                        Text(backupDate.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("恢复") { restoreLatestBackup() }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private var nearbyPanel: some View {
        panel {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("附近的 Veil", systemImage: "laptopcomputer.and.arrow.down")
                        .font(.headline)
                    Spacer()
                    Picker("", selection: $nearbyMode) {
                        ForEach(NearbySyncMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }

                Divider()

                switch nearbyMode {
                case .send:
                    nearbySendContent
                case .receive:
                    nearbyReceiveContent
                }
            }
        }
    }

    private var nearbySendContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                statusLabel(nearby.statusMessage, active: nearby.isBrowsing)
                Spacer()
                Button {
                    nearby.startBrowsing()
                } label: {
                    Label(nearby.isBrowsing ? "重新扫描" : "扫描", systemImage: "arrow.clockwise")
                }
            }

            if let code = nearby.verificationCode {
                HStack {
                    Text("确认码").foregroundColor(.secondary)
                    Spacer()
                    Text(code)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }

            ForEach(nearby.discoveredPeers) { peer in
                HStack(spacing: 10) {
                    Image(systemName: "laptopcomputer")
                        .foregroundColor(.secondary)
                        .frame(width: 22)
                    Text(peer.displayName)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        sendConfiguration(to: peer)
                    } label: {
                        Label("发送", systemImage: "paperplane")
                    }
                }
                .padding(.vertical, 5)
            }

            if nearby.isBrowsing, nearby.discoveredPeers.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在查找设备")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }

    private var nearbyReceiveContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("接收时显示的设备名称", text: $nearbyDeviceName)
                .textFieldStyle(.roundedBorder)
                .disabled(nearby.isAdvertising)
            HStack {
                statusLabel(nearby.statusMessage, active: nearby.isAdvertising)
                Spacer()
                Button {
                    if nearby.isAdvertising {
                        nearby.stop()
                    } else {
                        nearby.startReceiving(displayName: nearbyDeviceName)
                    }
                } label: {
                    Label(
                        nearby.isAdvertising ? "停止接收" : "允许接收",
                        systemImage: nearby.isAdvertising ? "stop.circle" : "antenna.radiowaves.left.and.right"
                    )
                }
            }
            LabeledContent("本机名称") {
                Text(nearby.localDeviceName)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var exportPasswordIsValid: Bool {
        !passwordWasEntered || (!exportPassword.isEmpty && exportPassword == exportPasswordConfirmation)
    }

    private var passwordWasEntered: Bool {
        !exportPassword.isEmpty || !exportPasswordConfirmation.isEmpty
    }

    private func snapshotMetric(value: String, title: String, icon: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.headline.monospacedDigit())
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func statusLabel(_ text: String, active: Bool) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(active ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)
            Text(text)
                .font(.callout)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
            )
    }

    private func exportToFile() {
        do {
            let password = exportPassword.isEmpty ? nil : exportPassword
            let data = try appState.makeConfigurationData(password: password)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.veilConfiguration]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.nameFieldStringValue = "Veil-\(exportDateText()).veil"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            operationStatus = "已导出 \(appState.nodes.count) 个节点"
            appState.showToast("配置已导出")
            exportPassword = ""
            exportPasswordConfirmation = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.veilConfiguration]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        readConfigurationFile(url)
    }

    private func readConfigurationFile(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let size = values.fileSize, size > ConfigurationTransferService.maximumFileSize {
                throw VeilConfigurationError.fileTooLarge
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            stageConfiguration(data, sourceName: url.lastPathComponent)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func stageConfiguration(_ data: Data, sourceName: String) {
        do {
            if try ConfigurationTransferService.requiresPassword(data) {
                importSheet = .unlock(LockedConfigurationImport(data: data, sourceName: sourceName))
            } else {
                let payload = try appState.decodeConfigurationData(data)
                importSheet = .preview(PendingConfigurationImport(
                    payload: payload,
                    sourceName: sourceName
                ))
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importConfiguration(
        _ payload: VeilConfigurationPayload,
        mode: ConfigurationImportMode
    ) {
        guard !isImporting else { return }
        isImporting = true
        Task {
            do {
                try await appState.importConfiguration(payload, mode: mode)
                operationStatus = mode == .add ? "配置添加完成" : "配置替换完成"
                importSheet = nil
                nearby.stop()
            } catch {
                errorMessage = error.localizedDescription
            }
            isImporting = false
        }
    }

    private func restoreLatestBackup() {
        do {
            guard let payload = try appState.latestImportBackupPayload() else { return }
            importSheet = .preview(PendingConfigurationImport(
                payload: payload,
                sourceName: "上一次导入前备份",
                defaultMode: .replace
            ))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func sendConfiguration(to peer: NearbyVeilPeer) {
        do {
            let data = try appState.makeConfigurationData()
            nearby.connectAndSend(data, to: peer)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func processPendingExternalFile() {
        guard let url = appState.pendingConfigurationImportURL else { return }
        appState.pendingConfigurationImportURL = nil
        readConfigurationFile(url)
    }

    private func exportDateText() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter.string(from: Date())
    }
}

private struct UnlockVeilConfigurationSheet: View {
    @State private var password = ""
    @State private var errorMessage: String?

    let sourceName: String
    let onUnlock: (String) throws -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("解锁配置").font(.headline)
            Text(sourceName)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            SecureField("密码", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit(unlock)
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                Button("解锁", action: unlock)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func unlock() {
        do {
            try onUnlock(password)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct ConfigurationImportPreviewSheet: View {
    @State private var importMode: ConfigurationImportMode

    let pending: PendingConfigurationImport
    let isImporting: Bool
    let onCancel: () -> Void
    let onImport: (ConfigurationImportMode) -> Void

    init(
        pending: PendingConfigurationImport,
        isImporting: Bool,
        onCancel: @escaping () -> Void,
        onImport: @escaping (ConfigurationImportMode) -> Void
    ) {
        self.pending = pending
        self.isImporting = isImporting
        self.onCancel = onCancel
        self.onImport = onImport
        _importMode = State(initialValue: pending.defaultMode)
    }

    var body: some View {
        let summary = pending.payload.summary
        VStack(alignment: .leading, spacing: 16) {
            Text("导入配置").font(.headline)
            Text(pending.sourceName)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)

            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
                GridRow {
                    previewValue("订阅", value: summary.subscriptionCount)
                    previewValue("节点", value: summary.nodeCount)
                }
                GridRow {
                    previewValue("自定义组", value: summary.groupCount)
                    previewValue("规则", value: summary.ruleCount)
                }
            }

            Divider()

            LabeledContent("创建时间") {
                Text(summary.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
            LabeledContent("链式代理") {
                Text(summary.hasChainProxy ? "已配置" : "未启用")
            }

            Divider()

            Picker("导入方式", selection: $importMode) {
                ForEach(ConfigurationImportMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Text(importMode.detail)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .disabled(isImporting)
                Button {
                    onImport(importMode)
                } label: {
                    if isImporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(importMode == .add ? "添加配置" : "覆盖并替换")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isImporting)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func previewValue(_ title: String, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)").font(.title3.bold().monospacedDigit())
            Text(title).font(.caption).foregroundColor(.secondary)
        }
        .frame(width: 130, alignment: .leading)
    }
}
