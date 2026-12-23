import Foundation

/// 5 分钟续位判定结果（对齐边界样本 A state-boundary-timeout.json）
public enum ResumeDecision: Equatable, Sendable {
    /// 距今 <= 5 分钟：直接延续上次位置
    case resumeSavedPosition(ManorSaveState)
    /// 距今 > 5 分钟：出生点出生 + 显示「继续上次位置」按钮
    case spawnOriginWithResumeButton(savedState: ManorSaveState)
}

/// M8 App 端统一存档状态入口（依据契约 v0.3：九字段冻结，pitch 不进同步）
public actor StateStore {
    private let localStore: LocalSaveStore
    private let syncClient: SyncClient?
    private var state: ManorSaveState = .defaultState
    private var etag: String?
    private var lastSyncedAt: Date?
    private var status: SyncStatus = .pending
    private var pendingFields: [String: Any] = [:]
    private var pendingWriteId: String = UUID().uuidString
    private var lastActiveAt: String?
    private var onChangeHandler: (([String]) -> Void)?

    public init(localStore: LocalSaveStore, syncClient: SyncClient?) {
        self.localStore = localStore
        self.syncClient = syncClient
    }

    public func setOnChange(_ handler: @escaping ([String]) -> Void) {
        self.onChangeHandler = handler
    }

    public func current() -> ManorSaveState {
        state
    }

    public func syncStatus() -> (status: SyncStatus, lastSyncedAt: Date?) {
        (status, lastSyncedAt)
    }

    /// 5 分钟续位规则判定
    public static func evaluateResume(savedState: ManorSaveState, updatedAtISO: String?, now: Date = Date()) -> ResumeDecision {
        guard let ts = updatedAtISO,
              let date = ISO8601DateFormatter().date(from: ts) else {
            return .spawnOriginWithResumeButton(savedState: savedState)
        }
        if now.timeIntervalSince(date) <= 300.0 {
            return .resumeSavedPosition(savedState)
        }
        return .spawnOriginWithResumeButton(savedState: savedState)
    }

    /// 位置组整体写入（x/y/z/yaw，pitch 不进同步）
    public func updatePosition(x: Double, y: Double, z: Double, yaw: Double, activeAt: Date = Date()) {
        state.x = x
        state.y = y
        state.z = z
        state.yaw = yaw
        state.normalizeInPlace()
        pendingFields["x"] = state.x
        pendingFields["y"] = state.y
        pendingFields["z"] = state.z
        pendingFields["yaw"] = state.yaw
        lastActiveAt = ISO8601DateFormatter().string(from: activeAt)
        status = .pending
    }

    /// 单字段写入（mood / view / phase / lastPlace）
    public func update(mood: Int? = nil, view: ManorSaveState.ViewMode? = nil, phase: ManorSaveState.DayPhase? = nil, lastPlace: String? = nil) {
        var changed: [String] = []
        if let m = mood {
            state.mood = min(100, max(0, m))
            pendingFields["mood"] = state.mood
            changed.append("mood")
        }
        if let v = view {
            state.view = v
            pendingFields["view"] = v.rawValue
            changed.append("view")
        }
        if let p = phase {
            state.phase = p
            pendingFields["phase"] = p.rawValue
            changed.append("phase")
        }
        if let lp = lastPlace, !lp.isEmpty {
            state.lastPlace = String(lp.prefix(60))
            pendingFields["lastPlace"] = state.lastPlace
            changed.append("lastPlace")
        }
        if !changed.isEmpty {
            status = .pending
            onChangeHandler?(changed)
        }
    }

    /// 立即落盘并尝试上送（12 秒周期 / 退后台 / 传送完成时调用）
    public func flush(reason: String) async {
        _ = reason
        try? await localStore.save(state, updatedAt: lastActiveAt, etag: etag)
        guard let client = syncClient, !pendingFields.isEmpty else { return }
        do {
            let resp = try await client.pushFields(fields: pendingFields, writeId: pendingWriteId, lastActiveAt: lastActiveAt)
            etag = resp.etag
            lastSyncedAt = Date()
            status = .synced
            pendingFields.removeAll()
            pendingWriteId = UUID().uuidString
            if !resp.mergedFields.isEmpty {
                onChangeHandler?(resp.mergedFields)
            }
        } catch {
            // 保留 pendingFields 与原 pendingWriteId，等待下次幂等重试
            status = .pending
        }
    }
}
