import Foundation
import RealityKit
import simd
import Combine

// MARK: - 相机系统（高位俯视跟随定版）
//
// 定版语义（luo 真机验收口径，历史教训逐条防住）：
// - 高位俯视跟随：镜头在高处俯视人物、近距离跟随居中（全域统一一种视角）
// - 单指滑 = 只转视角（yaw/pitch），绝不缩放；双指捏合 = 只缩放距离，绝不转
// - 镜头不低于人物、不钻地面：俯仰与高度下限钳制
// - 室内镜头不穿出房子：按房间/楼层档位限距 + 射线回收（骨架：限距 + 高度钳制）
// - 缩放平滑无跳变：目标距离 + 临界阻尼平滑
// 四模式：follow（俯视跟随）/ firstPerson（第一人称）/ free（自由视角升降）

enum CameraMode: String, Sendable, CaseIterable {
    case follow
    case firstPerson
    case free
}

/// 房间/楼层镜头档位（M3 提供数值，M1 执行；未提供时用全局默认）
struct CameraDistanceTier: Sendable {
    var minDistance: Float
    var maxDistance: Float
    var defaultDistance: Float
    var defaultPitch: Float // 俯视角（弧度，负值向下看）

    static let hall = CameraDistanceTier(minDistance: 3.5, maxDistance: 16, defaultDistance: 8.5, defaultPitch: -0.72)
    static let room = CameraDistanceTier(minDistance: 2.2, maxDistance: 7, defaultDistance: 4.2, defaultPitch: -0.62)
    static let smallRoom = CameraDistanceTier(minDistance: 1.6, maxDistance: 4.5, defaultDistance: 2.8, defaultPitch: -0.55)
    static let outdoor = CameraDistanceTier(minDistance: 4, maxDistance: 30, defaultDistance: 11, defaultPitch: -0.78)

    static func tier(forFloor floor: ManorFloor, roomAreaSqm: Float? = nil) -> CameraDistanceTier {
        if let area = roomAreaSqm {
            if area < 14 { return .smallRoom }
            if area < 45 { return .room }
            return .hall
        }
        return floor == .out ? .outdoor : .hall
    }
}

@MainActor
final class CameraRig: ObservableObject {
    /// 相机实体（挂 PerspectiveCameraComponent），由 ContentView 加入场景
    let cameraEntity = Entity()

    @Published var mode: CameraMode = .follow
    @Published private(set) var yaw: Float = 0
    @Published private(set) var pitch: Float = CameraDistanceTier.hall.defaultPitch
    @Published private(set) var distance: Float = CameraDistanceTier.hall.defaultDistance

    /// 跟随目标（主角位置，由 M6 角色控制器每帧写入）
    var targetPosition: SIMD3<Float> = SIMD3<Float>(0, 0, 5)
    /// 主角身高（镜头不低于人物头顶的钳制基准）
    var characterHeight: Float = 1.65

    private var targetYaw: Float = 0
    private var targetPitch: Float = CameraDistanceTier.hall.defaultPitch
    private var targetDistance: Float = CameraDistanceTier.hall.defaultDistance

    private var tier: CameraDistanceTier = .hall
    /// 自由视角的独立位置（free 模式不跟随人物）
    private var freePosition: SIMD3<Float> = SIMD3<Float>(0, 4, 12)

    // 钳制常量
    private let pitchMin: Float = -1.35 // 最陡俯视（接近正上方）
    private let pitchMax: Float = -0.12 // 最平（仍保持俯视，不低于人物平视）
    private let minCameraHeightAboveGround: Float = 0.45
    private let lookSensitivity: Float = 0.0052
    private let zoomSensitivity: Float = 1.0

    init() {
        cameraEntity.name = "ManorCamera"
        var camera = PerspectiveCameraComponent()
        camera.fieldOfViewInDegrees = 55
        camera.near = 0.08
        camera.far = 260
        cameraEntity.components.set(camera)
        updateCameraTransform(deltaTime: 1)
    }

    // MARK: - 输入接口（M7 手势层调用；语义写死，禁止合并判断）

    /// 单指滑转视角：dx/dy 为手指位移（点）。只改 yaw/pitch，绝不改 distance。
    func applyLookDrag(deltaX: Float, deltaY: Float) {
        targetYaw -= deltaX * lookSensitivity
        targetPitch -= deltaY * lookSensitivity
        targetPitch = min(max(targetPitch, pitchMin), pitchMax)
        targetYaw = SceneData.normalizeAngle(targetYaw)
    }

    /// 双指捏合缩放：scale 为捏合倍率（>1 放大=拉近）。只改 distance，绝不改 yaw/pitch。
    func applyPinchZoom(scale: Float) {
        guard scale > 0, scale.isFinite else { return }
        let proposed = targetDistance / pow(scale, zoomSensitivity)
        targetDistance = min(max(proposed, tier.minDistance), tier.maxDistance)
    }

    /// 摇杆/键盘的离散缩放步进（无障碍与手柄用）
    func stepZoom(inward: Bool) {
        let factor: Float = inward ? 0.85 : 1.18
        targetDistance = min(max(targetDistance * factor, tier.minDistance), tier.maxDistance)
    }

    // MARK: - 模式与档位

    func setMode(_ newMode: CameraMode) {
        guard newMode != mode else { return }
        if newMode == .free {
            freePosition = cameraEntity.position
        }
        mode = newMode
        updateCameraTransform(deltaTime: 1)
    }

    /// 按楼层/房间切换距离档位（自动缩放执行口，参数由 M3/场景数据提供）
    func applyTier(floor: ManorFloor, roomAreaSqm: Float? = nil) {
        tier = CameraDistanceTier.tier(forFloor: floor, roomAreaSqm: roomAreaSqm)
        targetDistance = min(max(targetDistance, tier.minDistance), tier.maxDistance)
        if mode == .follow {
            targetPitch = min(max(tier.defaultPitch, pitchMin), pitchMax)
        }
    }

    /// 传送落地：位置与朝向原子应用（防先落点后转头穿墙）
    func teleport(to position: Vec3, yaw newYaw: Float) {
        targetPosition = position.simd
        targetYaw = SceneData.normalizeAngle(newYaw)
        yaw = targetYaw
        targetPitch = tier.defaultPitch
        pitch = targetPitch
        targetDistance = tier.defaultDistance
        distance = targetDistance
        updateCameraTransform(deltaTime: 1)
    }

    /// 自由视角升降（M7 自由模式按钮/双指上下滑）
    func applyFreeMove(forward: Float, right: Float, up: Float, deltaTime: Float) {
        guard mode == .free else { return }
        let speed: Float = 6.0
        let forwardVec = SIMD3<Float>(-sin(yaw), 0, -cos(yaw))
        let rightVec = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        freePosition += (forwardVec * forward + rightVec * right + SIMD3<Float>(0, 1, 0) * up) * speed * deltaTime
        freePosition.y = max(freePosition.y, minCameraHeightAboveGround)
    }

    // MARK: - 每帧更新

    /// 由渲染循环每帧调用：平滑趋近目标值并钳制，防跳变/穿地/低于人物。
    func update(deltaTime: Float, characterPosition: SIMD3<Float>) {
        targetPosition = characterPosition
        let dt = min(max(deltaTime, 0), 0.05)
        // 临界阻尼式平滑：系数与帧率无关
        let yawAlpha = 1 - exp(-14 * dt)
        let pitchAlpha = 1 - exp(-12 * dt)
        let distAlpha = 1 - exp(-10 * dt)

        var yawDelta = SceneData.normalizeAngle(targetYaw - yaw)
        if abs(yawDelta) < 0.0001 { yawDelta = 0 }
        yaw = SceneData.normalizeAngle(yaw + yawDelta * yawAlpha)
        pitch += (targetPitch - pitch) * pitchAlpha
        distance += (targetDistance - distance) * distAlpha
        pitch = min(max(pitch, pitchMin), pitchMax)
        distance = min(max(distance, tier.minDistance), tier.maxDistance)

        updateCameraTransform(deltaTime: dt)
    }

    private func updateCameraTransform(deltaTime: Float) {
        switch mode {
        case .follow:
            // 高位俯视：以人物头顶上方为注视点，相机在人物后上方
            let focus = targetPosition + SIMD3<Float>(0, characterHeight * 0.72, 0)
            let horizontal = distance * cos(pitch)
            let vertical = -distance * sin(pitch) // pitch 为负 → 相机在注视点上方
            var camPos = focus + SIMD3<Float>(sin(yaw) * horizontal, vertical, cos(yaw) * horizontal)
            // 不钻地面、不低于人物：高度下限钳制
            let groundY = targetPosition.y
            let minY = groundY + minCameraHeightAboveGround
            let headY = groundY + characterHeight
            camPos.y = max(camPos.y, max(minY, headY + 0.25))
            cameraEntity.position = camPos
            cameraEntity.look(at: focus, from: camPos, relativeTo: nil)
        case .firstPerson:
            let eye = targetPosition + SIMD3<Float>(0, characterHeight * 0.92, 0)
            cameraEntity.position = eye
            let lookDir = SIMD3<Float>(-sin(yaw) * cos(pitch), sin(pitch) * 0.6, -cos(yaw) * cos(pitch))
            cameraEntity.look(at: eye + lookDir, from: eye, relativeTo: nil)
        case .free:
            cameraEntity.position = freePosition
            let lookDir = SIMD3<Float>(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
            cameraEntity.look(at: freePosition + lookDir, from: freePosition, relativeTo: nil)
        }
    }

    /// 相机当前位置（LOD 与碰撞回收用）
    var cameraPosition: SIMD3<Float> { cameraEntity.position }

    /// 室内防穿墙回收：给定墙面命中距离时把目标距离回收到命中点内侧
    /// （射线检测由 SceneContainer/M6 提供命中距离，骨架预留执行口）
    func applyWallRecoil(hitDistance: Float, margin: Float = 0.35) {
        let allowed = max(hitDistance - margin, tier.minDistance * 0.6)
        if targetDistance > allowed {
            targetDistance = allowed
        }
    }
}
