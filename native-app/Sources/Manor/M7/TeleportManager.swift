// M7 交互、传送与 UI — 传送管理器与完整执行链（依据契约 v0.5，严审 R2 已修）
// 完整链路：M1 真实碰撞三项校验（边界/开阔/地面）-> 发布 teleport.request -> 等待 scene.loaded（10 秒超时）
// -> 传送后复验（不过则回退原地）-> 成功后触发 M8 lastPlace 回写

import Foundation

public struct TeleportPointRecord: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let floor: String
    public let sceneId: String
    public let position: [Double] // [x, y, z]
}

public struct LandingCheckResult: Sendable, Equatable {
    public let inBounds: Bool
    public let isOpenSpace: Bool
    public let hasSolidGround: Bool
    public var isSafe: Bool { inBounds && isOpenSpace && hasSolidGround }
}

public protocol CollisionQueryProvider: AnyObject {
    func checkLandingSafety(position: [Double], sceneId: String) -> LandingCheckResult
}

public enum TeleportExecutionResult: Equatable, Sendable {
    case pendingSceneLoad(teleportId: String, targetSceneId: String)
    case completed(teleportId: String, lastPlace: String)
    case rejectedUnsafeLanding(teleportId: String, reason: String)
    case rolledBack(teleportId: String, restoredPosition: [Double], reason: String)
}

public final class TeleportManager {
    public static let sceneLoadTimeoutSeconds: TimeInterval = 10.0

    public let pointsById: [String: TeleportPointRecord]
    private let bridge: M7EventBusBridge
    private let collisionProvider: CollisionQueryProvider
    public var onWriteLastPlace: ((String) -> Void)?

    public private(set) var currentPosition: [Double] = [0.0, 0.0, 0.0]
    public private(set) var currentSceneId: String = "f1"
    public private(set) var pendingTeleportId: String?
    public private(set) var pendingTargetSceneId: String?
    public private(set) var pendingFallbackPosition: [Double]?
    public private(set) var pendingDeadline: Date?

    public init(
        points: [TeleportPointRecord],
        bridge: M7EventBusBridge,
        collisionProvider: CollisionQueryProvider
    ) {
        self.pointsById = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0) })
        self.bridge = bridge
        self.collisionProvider = collisionProvider
    }

    /// 发起传送：强制经由 CollisionQueryProvider 做真实三项校验（无默认 true 参数）
    public func requestTeleport(teleportId: String, now: Date = Date()) -> TeleportExecutionResult {
        guard let tp = pointsById[teleportId] else {
            return .rejectedUnsafeLanding(teleportId: teleportId, reason: "传送点不存在")
        }
        let check = collisionProvider.checkLandingSafety(position: tp.position, sceneId: tp.sceneId)
        guard check.isSafe else {
            let reason = !check.inBounds ? "坐标越界/虚空" : (!check.isOpenSpace ? "落点贴墙/障碍物内" : "无有效地面支撑")
            return .rejectedUnsafeLanding(teleportId: teleportId, reason: reason)
        }

        pendingTeleportId = tp.id
        pendingTargetSceneId = tp.sceneId
        pendingFallbackPosition = currentPosition
        pendingDeadline = now.addingTimeInterval(Self.sceneLoadTimeoutSeconds)
        bridge.publishTeleport(teleportId: tp.id)
        return .pendingSceneLoad(teleportId: tp.id, targetSceneId: tp.sceneId)
    }

    /// 收到 M1 scene.loaded 回执后执行传送后复验：通过则落位并回写 lastPlace，不过则回退原地
    public func handleSceneLoaded(sceneId: String, now: Date = Date()) -> TeleportExecutionResult? {
        guard let tid = pendingTeleportId, let targetScene = pendingTargetSceneId, sceneId == targetScene else {
            return nil
        }
        let fallback = pendingFallbackPosition ?? currentPosition
        defer { clearPending() }

        if let deadline = pendingDeadline, now > deadline {
            currentPosition = fallback
            return .rolledBack(teleportId: tid, restoredPosition: fallback, reason: "等待scene.loaded超过10秒超时回退")
        }
        guard let tp = pointsById[tid] else {
            currentPosition = fallback
            return .rolledBack(teleportId: tid, restoredPosition: fallback, reason: "目标传送点失效")
        }
        let postCheck = collisionProvider.checkLandingSafety(position: tp.position, sceneId: sceneId)
        guard postCheck.isSafe else {
            currentPosition = fallback
            return .rolledBack(teleportId: tid, restoredPosition: fallback, reason: "传送后复验不安全已回退原地")
        }

        currentPosition = tp.position
        currentSceneId = sceneId
        onWriteLastPlace?(tp.id)
        return .completed(teleportId: tp.id, lastPlace: tp.id)
    }

    /// 超时轮询检查：超过 10 秒未收到 scene.loaded 自动回退原地
    public func checkTimeout(now: Date = Date()) -> TeleportExecutionResult? {
        guard let tid = pendingTeleportId, let deadline = pendingDeadline, now > deadline else {
            return nil
        }
        let fallback = pendingFallbackPosition ?? currentPosition
        clearPending()
        currentPosition = fallback
        return .rolledBack(teleportId: tid, restoredPosition: fallback, reason: "10秒超时自动回退原地")
    }

    private func clearPending() {
        pendingTeleportId = nil
        pendingTargetSceneId = nil
        pendingFallbackPosition = nil
        pendingDeadline = nil
    }
}

/// 遥控器视图模型（发布 remote.tv / remote.curtain / remote.light）
public final class RemoteControlViewModel {
    private let bridge: M7EventBusBridge

    public init(bridge: M7EventBusBridge) {
        self.bridge = bridge
    }

    public func activateF4CinemaPreset(channelId: String = "ch-placeholder-01") {
        bridge.publishRemoteTV(action: "selectChannel", channelId: channelId, value: nil)
        bridge.publishRemoteCurtain(curtainId: "f4-living-curtain", action: "close", openness: 0.0)
        bridge.publishRemoteLight(lightId: "f4-living-light", action: "setBrightness", brightness: 0.1, colorHex: nil)
    }
}
