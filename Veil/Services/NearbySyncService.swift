import Foundation
import Combine
import MultipeerConnectivity

struct NearbyVeilPeer: Identifiable, Equatable {
    let id: String
    let displayName: String
    fileprivate let peerID: MCPeerID

    static func == (lhs: NearbyVeilPeer, rhs: NearbyVeilPeer) -> Bool {
        lhs.id == rhs.id
    }
}

struct NearbySyncInvitation: Identifiable {
    let id = UUID()
    let peerName: String
    let verificationCode: String
}

struct NearbyReceivedConfiguration: Identifiable {
    let id = UUID()
    let data: Data
    let peerName: String
}

/// 附近 Veil 发现与加密传输。只在同步页主动开启时工作，离开页面立即停止。
@MainActor
final class NearbySyncService: NSObject, ObservableObject {
    private static let serviceType = "veil-sync"
    private nonisolated static let maximumWireSize = 28 * 1024 * 1024

    @Published private(set) var discoveredPeers: [NearbyVeilPeer] = []
    @Published private(set) var isBrowsing = false
    @Published private(set) var isAdvertising = false
    @Published private(set) var statusMessage = "未启动"
    @Published private(set) var verificationCode: String?
    @Published var pendingInvitation: NearbySyncInvitation?
    @Published var receivedConfiguration: NearbyReceivedConfiguration?

    @Published private(set) var localDeviceName: String

    private var localPeerID: MCPeerID
    private var session: MCSession
    private var browser: MCNearbyServiceBrowser?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var scanTimeoutTask: Task<Void, Never>?
    private var pendingInvitationHandler: ((Bool, MCSession?) -> Void)?
    private var queuedConfiguration: Data?
    private var queuedPeerID: MCPeerID?
    private var isActive = false

    private struct WireMessage: Codable {
        enum Kind: String, Codable {
            case configuration
            case acknowledgement
        }

        let kind: Kind
        let payload: Data?
    }

    override init() {
        let hostName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let displayName = Self.validDisplayName("Veil · \(hostName)")
        let peer = MCPeerID(displayName: displayName)
        localDeviceName = displayName
        localPeerID = peer
        session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        super.init()
        session.delegate = self
    }

    func startBrowsing() {
        stop()
        isActive = true
        let browser = MCNearbyServiceBrowser(peer: localPeerID, serviceType: Self.serviceType)
        browser.delegate = self
        self.browser = browser
        isBrowsing = true
        statusMessage = "正在扫描附近的 Veil"
        browser.startBrowsingForPeers()
        scanTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            self?.finishBrowsing()
        }
    }

    func startReceiving(displayName: String) {
        stop()
        rebuildIdentity(displayName: displayName)
        isActive = true
        let advertiser = MCNearbyServiceAdvertiser(
            peer: localPeerID,
            discoveryInfo: ["version": "1"],
            serviceType: Self.serviceType
        )
        advertiser.delegate = self
        self.advertiser = advertiser
        isAdvertising = true
        statusMessage = "正在等待附近的 Veil"
        advertiser.startAdvertisingPeer()
    }

    func connectAndSend(_ data: Data, to peer: NearbyVeilPeer) {
        guard data.count <= ConfigurationTransferService.maximumFileSize else {
            statusMessage = VeilConfigurationError.fileTooLarge.localizedDescription
            return
        }
        guard let browser else {
            statusMessage = "请先扫描附近设备"
            return
        }
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        queuedConfiguration = data
        queuedPeerID = peer.peerID
        verificationCode = code
        statusMessage = "等待“\(peer.displayName)”确认"
        browser.invitePeer(
            peer.peerID,
            to: session,
            withContext: Data(code.utf8),
            timeout: 30
        )
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        browser.stopBrowsingForPeers()
        isBrowsing = false
    }

    func acceptInvitation() {
        guard let handler = pendingInvitationHandler else { return }
        advertiser?.stopAdvertisingPeer()
        isAdvertising = false
        pendingInvitationHandler = nil
        pendingInvitation = nil
        statusMessage = "正在建立加密连接"
        handler(true, session)
    }

    func rejectInvitation() {
        pendingInvitationHandler?(false, nil)
        pendingInvitationHandler = nil
        pendingInvitation = nil
        statusMessage = isAdvertising ? "正在等待附近的 Veil" : "已拒绝连接"
    }

    func clearReceivedConfiguration() {
        receivedConfiguration = nil
    }

    func stop() {
        isActive = false
        pendingInvitationHandler?(false, nil)
        pendingInvitationHandler = nil
        pendingInvitation = nil
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        browser?.stopBrowsingForPeers()
        browser?.delegate = nil
        browser = nil
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        advertiser = nil
        session.disconnect()
        queuedConfiguration = nil
        queuedPeerID = nil
        discoveredPeers = []
        isBrowsing = false
        isAdvertising = false
        verificationCode = nil
        statusMessage = "未启动"
    }

    private func finishBrowsing() {
        guard isBrowsing else { return }
        browser?.stopBrowsingForPeers()
        scanTimeoutTask = nil
        isBrowsing = false
        statusMessage = discoveredPeers.isEmpty
            ? "扫描已结束，未发现设备"
            : "扫描已结束，发现 \(discoveredPeers.count) 台设备"
    }

    private func rebuildIdentity(displayName: String) {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let resolved = Self.validDisplayName(trimmed.isEmpty ? "Veil · \(fallback)" : trimmed)
        let peer = MCPeerID(displayName: resolved)
        let newSession = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        newSession.delegate = self
        session.delegate = nil
        localDeviceName = resolved
        localPeerID = peer
        session = newSession
    }

    /// MCPeerID 名称最多 63 个 UTF-8 字节，按字符截断可避免中文名称越界。
    private nonisolated static func validDisplayName(_ value: String) -> String {
        var result = ""
        for character in value {
            let candidate = result + String(character)
            guard candidate.utf8.count <= 63 else { break }
            result = candidate
        }
        return result.isEmpty ? "Veil" : result
    }

    private func handlePeerState(_ state: MCSessionState, peerID: MCPeerID) {
        guard isActive else { return }
        switch state {
        case .notConnected:
            if queuedPeerID == peerID {
                queuedConfiguration = nil
                queuedPeerID = nil
                statusMessage = "连接已断开"
            }
        case .connecting:
            statusMessage = "正在连接“\(peerID.displayName)”"
        case .connected:
            statusMessage = "已连接“\(peerID.displayName)”"
            if queuedPeerID == peerID, let data = queuedConfiguration {
                do {
                    try send(
                        WireMessage(kind: .configuration, payload: data),
                        to: [peerID]
                    )
                    queuedConfiguration = nil
                    statusMessage = "配置已发送，等待对方接收"
                } catch {
                    statusMessage = "发送失败：\(error.localizedDescription)"
                }
            }
        @unknown default:
            statusMessage = "连接状态未知"
        }
    }

    private func handleReceivedData(_ data: Data, from peerID: MCPeerID) {
        guard isActive, data.count <= Self.maximumWireSize,
              let message = try? JSONDecoder().decode(WireMessage.self, from: data) else {
            statusMessage = "收到的配置数据无效"
            return
        }
        switch message.kind {
        case .configuration:
            guard let payload = message.payload,
                  payload.count <= ConfigurationTransferService.maximumFileSize else {
                statusMessage = "收到的配置文件过大"
                return
            }
            receivedConfiguration = NearbyReceivedConfiguration(
                data: payload,
                peerName: peerID.displayName
            )
            statusMessage = "已收到“\(peerID.displayName)”的配置"
            try? send(WireMessage(kind: .acknowledgement, payload: nil), to: [peerID])
        case .acknowledgement:
            statusMessage = "配置已送达“\(peerID.displayName)”"
        }
    }

    private func send(_ message: WireMessage, to peers: [MCPeerID]) throws {
        let data = try JSONEncoder().encode(message)
        guard data.count <= Self.maximumWireSize else { throw VeilConfigurationError.fileTooLarge }
        try session.send(data, toPeers: peers, with: .reliable)
    }

    private func addDiscoveredPeer(_ peerID: MCPeerID) {
        let peer = NearbyVeilPeer(
            id: "\(peerID.displayName)-\(peerID.hash)",
            displayName: peerID.displayName,
            peerID: peerID
        )
        guard !discoveredPeers.contains(where: { $0.id == peer.id }) else { return }
        discoveredPeers.append(peer)
        discoveredPeers.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        statusMessage = "发现 \(discoveredPeers.count) 台设备"
    }

    private func removeDiscoveredPeer(_ peerID: MCPeerID) {
        discoveredPeers.removeAll { $0.peerID == peerID }
        statusMessage = discoveredPeers.isEmpty ? "未发现附近设备" : "发现 \(discoveredPeers.count) 台设备"
    }
}

extension NearbySyncService: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(
        _ browser: MCNearbyServiceBrowser,
        foundPeer peerID: MCPeerID,
        withDiscoveryInfo info: [String: String]?
    ) {
        Task { @MainActor [weak self] in
            self?.addDiscoveredPeer(peerID)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor [weak self] in
            self?.removeDiscoveredPeer(peerID)
        }
    }

    nonisolated func browser(
        _ browser: MCNearbyServiceBrowser,
        didNotStartBrowsingForPeers error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.scanTimeoutTask?.cancel()
            self?.scanTimeoutTask = nil
            self?.isBrowsing = false
            self?.statusMessage = "扫描失败：\(error.localizedDescription)"
        }
    }
}

extension NearbySyncService: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        let code = context.flatMap { String(data: $0, encoding: .utf8) } ?? "------"
        Task { @MainActor [weak self] in
            guard let self, self.isActive else {
                invitationHandler(false, nil)
                return
            }
            self.pendingInvitationHandler?(false, nil)
            self.pendingInvitationHandler = invitationHandler
            self.pendingInvitation = NearbySyncInvitation(
                peerName: peerID.displayName,
                verificationCode: code
            )
            self.statusMessage = "收到“\(peerID.displayName)”的连接请求"
        }
    }

    nonisolated func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didNotStartAdvertisingPeer error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.isAdvertising = false
            self?.statusMessage = "接收服务启动失败：\(error.localizedDescription)"
        }
    }
}

extension NearbySyncService: MCSessionDelegate {
    nonisolated func session(
        _ session: MCSession,
        peer peerID: MCPeerID,
        didChange state: MCSessionState
    ) {
        Task { @MainActor [weak self] in
            self?.handlePeerState(state, peerID: peerID)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard data.count <= Self.maximumWireSize else { return }
        Task { @MainActor [weak self] in
            self?.handleReceivedData(data, from: peerID)
        }
    }

    nonisolated func session(
        _ session: MCSession,
        didReceive stream: InputStream,
        withName streamName: String,
        fromPeer peerID: MCPeerID
    ) {
        stream.close()
    }

    nonisolated func session(
        _ session: MCSession,
        didStartReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        with progress: Progress
    ) {}

    nonisolated func session(
        _ session: MCSession,
        didFinishReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        at localURL: URL?,
        withError error: Error?
    ) {}
}
