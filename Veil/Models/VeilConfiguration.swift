import Foundation

enum ConfigurationImportMode: String, CaseIterable, Identifiable {
    case add
    case replace

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .add: return "添加"
        case .replace: return "覆盖并替换"
        }
    }

    var detail: String {
        switch self {
        case .add:
            return "保留本机配置，追加不重复的订阅、节点、规则和分组。"
        case .replace:
            return "使用接收到的内容替换本机代理配置，本机端口和外观设置不变。"
        }
    }
}

/// 可跨设备迁移的设置。端口、开机启动、外观和实时 UI 开关保留目标 Mac 的本机值。
struct VeilPortableSettings: Codable {
    var mode: ProxyMode
    var selectedNodeID: UUID?
    var customRules: [CustomRule]
    var autoRefreshSubscriptions: Bool
    var autoRefreshIntervalHours: Int
    var allowLAN: Bool
    var lanUsername: String
    var lanPassword: String
    var chainProxyEnabled: Bool
    var chainEntryNodeIDs: [UUID]
    var chainExitNodeIDs: [UUID]
    var customNodeGroups: [CustomNodeGroup]

    init(settings: AppSettings) {
        mode = settings.mode
        selectedNodeID = settings.selectedNodeID
        customRules = settings.customRules
        autoRefreshSubscriptions = settings.autoRefreshSubscriptions
        autoRefreshIntervalHours = settings.autoRefreshIntervalHours
        allowLAN = settings.allowLAN
        lanUsername = settings.lanUsername
        lanPassword = settings.lanPassword
        chainProxyEnabled = settings.chainProxyEnabled
        chainEntryNodeIDs = settings.chainEntryNodeIDs
        chainExitNodeIDs = settings.chainExitNodeIDs
        customNodeGroups = settings.customNodeGroups
    }

    func applying(to localSettings: AppSettings) -> AppSettings {
        var result = localSettings
        result.mode = mode
        result.selectedNodeID = selectedNodeID
        result.customRules = customRules
        result.autoRefreshSubscriptions = autoRefreshSubscriptions
        result.autoRefreshIntervalHours = autoRefreshIntervalHours
        result.allowLAN = allowLAN
        result.lanUsername = lanUsername
        result.lanPassword = lanPassword
        result.chainProxyEnabled = chainProxyEnabled
        result.chainEntryNodeIDs = chainEntryNodeIDs
        result.chainExitNodeIDs = chainExitNodeIDs
        result.customNodeGroups = customNodeGroups
        return result
    }
}

/// `.veil` 文件与局域网传输共用的配置快照。
struct VeilConfigurationPayload: Codable {
    static let currentFormatVersion = 1

    var formatVersion: Int
    var createdAt: Date
    var sourceAppVersion: String
    var subscriptions: [Subscription]
    var nodes: [ProxyNode]
    var settings: VeilPortableSettings

    init(
        createdAt: Date = Date(),
        sourceAppVersion: String,
        subscriptions: [Subscription],
        nodes: [ProxyNode],
        settings: AppSettings
    ) {
        formatVersion = Self.currentFormatVersion
        self.createdAt = createdAt
        self.sourceAppVersion = sourceAppVersion
        self.subscriptions = subscriptions
        self.nodes = nodes
        self.settings = VeilPortableSettings(settings: settings)
    }

    var summary: VeilConfigurationSummary {
        VeilConfigurationSummary(
            createdAt: createdAt,
            subscriptionCount: subscriptions.count,
            nodeCount: nodes.count,
            groupCount: settings.customNodeGroups.count,
            ruleCount: settings.customRules.count,
            hasChainProxy: settings.chainProxyEnabled
                && !settings.chainEntryNodeIDs.isEmpty
                && !settings.chainExitNodeIDs.isEmpty
        )
    }
}

struct VeilConfigurationSummary: Equatable {
    let createdAt: Date
    let subscriptionCount: Int
    let nodeCount: Int
    let groupCount: Int
    let ruleCount: Int
    let hasChainProxy: Bool
}
