import Foundation
import CryptoKit

/// 依据契约 v0.3 冻结的九字段存档模型（pitch 不持久化、不进同步）
public struct ManorSaveState: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var yaw: Double
    public var view: ViewMode
    public var phase: DayPhase
    public var mood: Int
    public var visits: Int
    public var lastPlace: String

    public enum ViewMode: String, Codable, Sendable {
        case fixed
        case free
        case first
    }

    public enum DayPhase: String, Codable, Sendable {
        case day
        case dusk
        case night
        case auto
    }

    public static let defaultState = ManorSaveState(
        x: 0.0,
        y: 0.0,
        z: 30.0,
        yaw: .pi,
        view: .fixed,
        phase: .auto,
        mood: 72,
        visits: 0,
        lastPlace: "主入口大道"
    )

    public mutating func normalizeInPlace() {
        x = min(80.0, max(-80.0, x.isFinite ? x : 0.0))
        y = min(20.0, max(-9.0, y.isFinite ? y : 0.0))
        z = min(60.0, max(-60.0, z.isFinite ? z : 30.0))
        if yaw.isFinite {
            var v = yaw
            while v > .pi { v -= 2.0 * .pi }
            while v < -.pi { v += 2.0 * .pi }
            yaw = v
        } else {
            yaw = 0.0
        }
        mood = min(100, max(0, mood))
        visits = min(100_000, max(0, visits))
        if lastPlace.count > 60 {
            lastPlace = String(lastPlace.prefix(60))
        }
    }
}

public struct LocalSaveEnvelope: Codable, Sendable {
    public var schemaVersion: Int
    public var state: ManorSaveState
    public var updatedAt: String?
    public var savedAt: String
    public var etag: String?
    public var checksum: String
}

/// 本地原子持久化：Documents/state/save.json + save.bak.json + save.tmp.json（与 M9 资源目录物理分离）
public actor LocalSaveStore {
    private let stateDir: URL
    private let mainURL: URL
    private let bakURL: URL
    private let tmpURL: URL

    public init(baseDocumentsURL: URL? = nil) throws {
        let docs = baseDocumentsURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.stateDir = docs.appendingPathComponent("state", isDirectory: true)
        self.mainURL = stateDir.appendingPathComponent("save.json")
        self.bakURL = stateDir.appendingPathComponent("save.bak.json")
        self.tmpURL = stateDir.appendingPathComponent("save.tmp.json")
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    }

    private func computeChecksum(for state: ManorSaveState) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 原子写：写 tmp -> fsync -> 校验 checksum -> 轮换旧主文件为 bak -> 原子替换主文件
    public func save(_ state: ManorSaveState, updatedAt: String?, etag: String?) throws {
        var clean = state
        clean.normalizeInPlace()
        let checksum = try computeChecksum(for: clean)
        let env = LocalSaveEnvelope(
            schemaVersion: 1,
            state: clean,
            updatedAt: updatedAt,
            savedAt: ISO8601DateFormatter().string(from: Date()),
            etag: etag,
            checksum: checksum
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(env)

        try bytes.write(to: tmpURL, options: [])
        let fh = try FileHandle(forUpdating: tmpURL)
        try fh.synchronize()
        try fh.close()

        // 校验刚写入的 tmp 文件
        let verifyData = try Data(contentsOf: tmpURL)
        let decoded = try JSONDecoder().decode(LocalSaveEnvelope.self, from: verifyData)
        guard try computeChecksum(for: decoded.state) == decoded.checksum else {
            throw NSError(domain: "M8.LocalSaveStore", code: 1001, userInfo: [NSLocalizedDescriptionKey: "本地临时存档校验失败"])
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: mainURL.path) {
            if fm.fileExists(atPath: bakURL.path) {
                try? fm.removeItem(at: bakURL)
            }
            try? fm.copyItem(at: mainURL, to: bakURL)
        }
        _ = try fm.replaceItemAt(mainURL, withItemAt: tmpURL)
    }

    /// 读主文件 -> 失败回退 bak -> 均失败返回 nil（绝不用默认值静默覆盖服务端好数据）
    public func load() -> (envelope: LocalSaveEnvelope, recoveredFromBackup: Bool)? {
        if let env = readAndVerify(url: mainURL) {
            return (env, false)
        }
        if let env = readAndVerify(url: bakURL) {
            return (env, true)
        }
        return nil
    }

    private func readAndVerify(url: URL) -> LocalSaveEnvelope? {
        guard let data = try? Data(contentsOf: url),
              let env = try? JSONDecoder().decode(LocalSaveEnvelope.self, from: data),
              let expected = try? computeChecksum(for: env.state),
              expected == env.checksum else {
            return nil
        }
        return env
    }
}
