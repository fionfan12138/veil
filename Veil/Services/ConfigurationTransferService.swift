import Foundation
import CryptoKit
import CommonCrypto
import Security
import UniformTypeIdentifiers

extension UTType {
    static let veilConfiguration = UTType(
        exportedAs: "com.veil.configuration",
        conformingTo: .data
    )
}

enum VeilConfigurationError: LocalizedError {
    case fileTooLarge
    case invalidFile
    case corruptedFile
    case unsupportedVersion(Int)
    case tooManyItems
    case duplicateIdentifiers
    case invalidNode(String)
    case passwordRequired
    case incorrectPassword
    case encryptionFailed
    case operationInProgress

    var errorDescription: String? {
        switch self {
        case .fileTooLarge:
            return "配置文件超过 20 MB"
        case .invalidFile:
            return "这不是有效的 Veil 配置文件"
        case .corruptedFile:
            return "配置文件内容不完整或已损坏"
        case .unsupportedVersion(let version):
            return "配置文件版本 \(version) 暂不受支持"
        case .tooManyItems:
            return "配置文件中的项目数量超出限制"
        case .duplicateIdentifiers:
            return "配置文件包含重复的数据标识"
        case .invalidNode(let name):
            return "节点“\(name)”的数据不完整"
        case .passwordRequired:
            return "这个配置文件需要密码"
        case .incorrectPassword:
            return "密码错误或配置文件已损坏"
        case .encryptionFailed:
            return "配置文件加密失败"
        case .operationInProgress:
            return "请等待当前的订阅更新或节点测速完成后再导入"
        }
    }
}

/// `.veil` 编解码、校验与引用清理。局域网传输只负责搬运这里生成的数据。
enum ConfigurationTransferService {
    static let maximumFileSize = 20 * 1024 * 1024

    private static let magic = "VEIL-CONFIGURATION"
    private static let maximumSubscriptions = 2_000
    private static let maximumNodes = 20_000
    private static let maximumGroups = 2_000
    private static let maximumRules = 10_000
    private static let keyDerivationRounds = 200_000

    private struct EncryptionMetadata: Codable {
        let algorithm: String
        let salt: Data
        let rounds: Int
    }

    private struct Envelope: Codable {
        let magic: String
        let envelopeVersion: Int
        let checksum: String
        let encryption: EncryptionMetadata?
        let payload: Data
    }

    static func encode(
        nodes: [ProxyNode],
        subscriptions: [Subscription],
        settings: AppSettings,
        password: String? = nil
    ) throws -> Data {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let payload = VeilConfigurationPayload(
            sourceAppVersion: version,
            subscriptions: subscriptions,
            nodes: nodes,
            settings: settings
        )
        let normalized = try normalize(payload)
        let payloadData = try makeEncoder().encode(normalized)
        let passwordValue = password ?? ""
        let storedPayload: Data
        let encryption: EncryptionMetadata?
        if passwordValue.isEmpty {
            storedPayload = payloadData
            encryption = nil
        } else {
            let salt = try randomData(count: 16)
            let key = try deriveKey(
                password: passwordValue,
                salt: salt,
                rounds: keyDerivationRounds
            )
            do {
                let sealed = try AES.GCM.seal(payloadData, using: key)
                guard let combined = sealed.combined else {
                    throw VeilConfigurationError.encryptionFailed
                }
                storedPayload = combined
                encryption = EncryptionMetadata(
                    algorithm: "PBKDF2-SHA256+A256GCM",
                    salt: salt,
                    rounds: keyDerivationRounds
                )
            } catch let error as VeilConfigurationError {
                throw error
            } catch {
                throw VeilConfigurationError.encryptionFailed
            }
        }
        let envelope = Envelope(
            magic: magic,
            envelopeVersion: 1,
            checksum: sha256(payloadData),
            encryption: encryption,
            payload: storedPayload
        )
        let data = try makeEncoder().encode(envelope)
        guard data.count <= maximumFileSize else { throw VeilConfigurationError.fileTooLarge }
        return data
    }

    static func requiresPassword(_ data: Data) throws -> Bool {
        try decodeEnvelope(data).encryption != nil
    }

    static func decode(_ data: Data, password: String? = nil) throws -> VeilConfigurationPayload {
        let envelope = try decodeEnvelope(data)
        let payloadData: Data
        if let encryption = envelope.encryption {
            guard encryption.algorithm == "PBKDF2-SHA256+A256GCM",
                  encryption.rounds > 0,
                  encryption.rounds <= 1_000_000 else {
                throw VeilConfigurationError.invalidFile
            }
            let passwordValue = password ?? ""
            guard !passwordValue.isEmpty else {
                throw VeilConfigurationError.passwordRequired
            }
            do {
                let key = try deriveKey(
                    password: passwordValue,
                    salt: encryption.salt,
                    rounds: encryption.rounds
                )
                let sealed = try AES.GCM.SealedBox(combined: envelope.payload)
                payloadData = try AES.GCM.open(sealed, using: key)
            } catch {
                throw VeilConfigurationError.incorrectPassword
            }
        } else {
            payloadData = envelope.payload
        }
        guard sha256(payloadData) == envelope.checksum else {
            throw VeilConfigurationError.corruptedFile
        }
        let payload: VeilConfigurationPayload
        do {
            payload = try makeDecoder().decode(VeilConfigurationPayload.self, from: payloadData)
        } catch {
            throw VeilConfigurationError.corruptedFile
        }
        return try normalize(payload)
    }

    private static func decodeEnvelope(_ data: Data) throws -> Envelope {
        guard data.count <= maximumFileSize else { throw VeilConfigurationError.fileTooLarge }
        let envelope: Envelope
        do {
            envelope = try makeDecoder().decode(Envelope.self, from: data)
        } catch {
            throw VeilConfigurationError.invalidFile
        }
        guard envelope.magic == magic, envelope.envelopeVersion == 1 else {
            throw VeilConfigurationError.invalidFile
        }
        return envelope
    }

    /// 清理无效引用但不更改节点/订阅 UUID，保证链式代理和自定义组在另一台 Mac 上仍能对应。
    static func normalize(_ payload: VeilConfigurationPayload) throws -> VeilConfigurationPayload {
        guard payload.formatVersion == VeilConfigurationPayload.currentFormatVersion else {
            throw VeilConfigurationError.unsupportedVersion(payload.formatVersion)
        }
        guard payload.subscriptions.count <= maximumSubscriptions,
              payload.nodes.count <= maximumNodes,
              payload.settings.customNodeGroups.count <= maximumGroups,
              payload.settings.customRules.count <= maximumRules else {
            throw VeilConfigurationError.tooManyItems
        }

        let subscriptionIDs = payload.subscriptions.map(\.id)
        let nodeIDs = payload.nodes.map(\.id)
        let groupIDs = payload.settings.customNodeGroups.map(\.id)
        let ruleIDs = payload.settings.customRules.map(\.id)
        guard Set(subscriptionIDs).count == subscriptionIDs.count,
              Set(nodeIDs).count == nodeIDs.count,
              Set(groupIDs).count == groupIDs.count,
              Set(ruleIDs).count == ruleIDs.count else {
            throw VeilConfigurationError.duplicateIdentifiers
        }

        for node in payload.nodes {
            guard !node.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !node.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (1...65_535).contains(node.port) else {
                throw VeilConfigurationError.invalidNode(node.name)
            }
        }

        var normalized = payload
        let validSubscriptionIDs = Set(subscriptionIDs)
        for index in normalized.nodes.indices {
            if let id = normalized.nodes[index].subscriptionID,
               !validSubscriptionIDs.contains(id) {
                normalized.nodes[index].subscriptionID = nil
            }
        }

        let validNodeIDs = Set(nodeIDs)
        if let selectedID = normalized.settings.selectedNodeID,
           !validNodeIDs.contains(selectedID) {
            normalized.settings.selectedNodeID = nil
        }

        var assignedChainIDs = Set<UUID>()
        normalized.settings.chainEntryNodeIDs = normalized.settings.chainEntryNodeIDs.filter {
            validNodeIDs.contains($0) && assignedChainIDs.insert($0).inserted
        }
        normalized.settings.chainExitNodeIDs = normalized.settings.chainExitNodeIDs.filter {
            validNodeIDs.contains($0) && assignedChainIDs.insert($0).inserted
        }
        normalized.settings.chainEntryNodeIDs.append(
            contentsOf: nodeIDs.filter { assignedChainIDs.insert($0).inserted }
        )

        for index in normalized.settings.customNodeGroups.indices {
            var seen = Set<UUID>()
            normalized.settings.customNodeGroups[index].nodeIDs =
                normalized.settings.customNodeGroups[index].nodeIDs.filter {
                    validNodeIDs.contains($0) && seen.insert($0).inserted
                }
        }
        normalized.settings.autoRefreshIntervalHours = min(
            max(normalized.settings.autoRefreshIntervalHours, 1),
            168
        )
        return normalized
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func randomData(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw VeilConfigurationError.encryptionFailed
        }
        return Data(bytes)
    }

    private static func deriveKey(password: String, salt: Data, rounds: Int) throws -> SymmetricKey {
        let passwordBytes = Array(password.utf8)
        let keyLength = 32
        var keyBytes = [UInt8](repeating: 0, count: keyLength)
        let status = passwordBytes.withUnsafeBytes { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                keyBytes.withUnsafeMutableBytes { keyBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.bindMemory(to: Int8.self).baseAddress,
                        passwordBytes.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(rounds),
                        keyBuffer.bindMemory(to: UInt8.self).baseAddress,
                        keyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw VeilConfigurationError.encryptionFailed }
        return SymmetricKey(data: Data(keyBytes))
    }
}
