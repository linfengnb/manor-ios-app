// M7 交互、传送与 UI — 输入控制器（v3，依据契约 v0.5，落实 R1' 四处 M1 InputIntent 语义对齐）
// 摇杆死区 0.12；推前进拉后退；手动激活强制关闭自动控制，松手绝不自动恢复
// 方案 (b) 语义 1:1 对齐 M1 InputIntent 枚举：jump(pressed/released)、interact(targetNodeId, kind)、cameraMode(枚举)、zoom(scale 倍率)

import Foundation

/// 与 M1 JumpIntent 1:1 对应的按下/松开状态（支持长按跳跃高度与键盘 Space 松开）
public enum M7JumpPhase: String, Codable, Sendable, Equatable {
    case pressed
    case released
}

/// 与 M1 InteractIntent.kind 1:1 对应的交互类型
public enum M7InteractKind: String, Codable, Sendable, Equatable {
    case talk
    case use
    case open
    case sit
    case generic
}

/// 与 M1 CameraMode 枚举 1:1 对应的三视角（不再用裸 String）
public enum M7CameraMode: String, Codable, Sendable, Equatable, CaseIterable {
    case first
    case fixed
    case free
}

/// M1 InputIntentBus 的语义 1:1 协议适配（避免同 target 重复定义 InputIntent 枚举，M1 侧 10 行胶水直连）
public protocol M1InputIntentSink: AnyObject {
    func publishMove(dx: Double, dz: Double, run: Bool)
    func publishLook(yawDelta: Double, pitchDelta: Double)
    /// 倍率语义（与 M1 ZoomIntent.scale 一致，1.0 为不变，>1 放大，<1 缩小）
    func publishZoom(scale: Double)
    /// 按下/松开双态（与 M1 JumpIntent.pressed / .released 一致）
    func publishJump(phase: M7JumpPhase)
    /// 目标节点与交互类型（与 M1 InteractIntent(targetNodeId:kind:) 一致）
    func publishInteract(targetNodeId: String?, kind: M7InteractKind)
    func publishSwimVertical(deltaY: Double)
    /// 强类型三视角枚举（与 M1 CameraMode 一致）
    func publishCameraMode(_ mode: M7CameraMode)
}

public final class InputController {
    public static let joystickDeadzone: Double = 0.12
    public static let minZoomScale: Double = 0.5
    public static let maxZoomScale: Double = 2.0

    public private(set) var autoControlEnabled: Bool = true
    public private(set) var activeCameraMode: M7CameraMode = .first
    public private(set) var lastMoveVector: (dx: Double, dz: Double) = (0.0, 0.0)
    public private(set) var jumpHeld: Bool = false

    private weak var intentSink: M1InputIntentSink?

    public init(intentSink: M1InputIntentSink? = nil) {
        self.intentSink = intentSink
    }

    public func setAutoControl(_ enabled: Bool) {
        autoControlEnabled = enabled
    }

    /// 虚拟摇杆输入：rawForward > 0 为推前进，< 0 为拉后退；死区 0.12
    public func handleJoystick(rawRight: Double, rawForward: Double, run: Bool = false) {
        let mag = (rawRight * rawRight + rawForward * rawForward).squareRoot()
        if mag < Self.joystickDeadzone {
            lastMoveVector = (0.0, 0.0)
            intentSink?.publishMove(dx: 0.0, dz: 0.0, run: false)
            // 铁律：松手回到零点绝不自动恢复 autoControlEnabled
            return
        }
        autoControlEnabled = false
        let dx = max(-1.0, min(1.0, rawRight))
        let dz = max(-1.0, min(1.0, rawForward))
        lastMoveVector = (dx, dz)
        intentSink?.publishMove(dx: dx, dz: dz, run: run)
    }

    /// 触控/外设跳跃键按下与松开双态发布
    public func handleJump(pressed: Bool) {
        if pressed && !jumpHeld {
            jumpHeld = true
            intentSink?.publishJump(phase: .pressed)
        } else if !pressed && jumpHeld {
            jumpHeld = false
            intentSink?.publishJump(phase: .released)
        }
    }

    /// 触控/键盘交互事件，显式携带目标与交互类型
    public func handleInteract(targetNodeId: String?, kind: M7InteractKind = .generic) {
        intentSink?.publishInteract(targetNodeId: targetNodeId, kind: kind)
    }

    /// 键盘 WASD / 方向键输入：任一方向键按下即关闭自动控制，松手不自动恢复；Space 精确追踪 pressed/released
    public func handleKeyboard(pressedKeys: Set<String>) {
        var dx = 0.0
        var dz = 0.0
        if pressedKeys.contains("W") || pressedKeys.contains("ArrowUp") { dz += 1.0 }
        if pressedKeys.contains("S") || pressedKeys.contains("ArrowDown") { dz -= 1.0 }
        if pressedKeys.contains("D") || pressedKeys.contains("ArrowRight") { dx += 1.0 }
        if pressedKeys.contains("A") || pressedKeys.contains("ArrowLeft") { dx -= 1.0 }
        if dx != 0.0 || dz != 0.0 {
            autoControlEnabled = false
        }
        lastMoveVector = (dx, dz)
        intentSink?.publishMove(dx: dx, dz: dz, run: pressedKeys.contains("Shift"))
        handleJump(pressed: pressedKeys.contains("Space"))
        if pressedKeys.contains("E") {
            intentSink?.publishInteract(targetNodeId: nil, kind: .generic)
        }
    }

    public func handleLook(yawDelta: Double, pitchDelta: Double) {
        intentSink?.publishLook(yawDelta: yawDelta, pitchDelta: pitchDelta)
    }

    /// 将增量缩放（如滚轮 delta）或手势倍率统一换算为 M1 倍率语义（scale）
    public func handleZoom(scale: Double) {
        let clamped = max(Self.minZoomScale, min(Self.maxZoomScale, scale))
        intentSink?.publishZoom(scale: clamped)
    }

    public func handleZoomDelta(_ delta: Double) {
        handleZoom(scale: 1.0 + delta)
    }

    public func handleSwimVertical(deltaY: Double) {
        autoControlEnabled = false
        intentSink?.publishSwimVertical(deltaY: max(-1.0, min(1.0, deltaY)))
    }

    public func selectCameraMode(_ mode: M7CameraMode) {
        activeCameraMode = mode
        intentSink?.publishCameraMode(mode)
    }
}
