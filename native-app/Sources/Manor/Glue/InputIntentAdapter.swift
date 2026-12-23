import Foundation
import simd

// MARK: - M7 → M1 输入意图适配器（Muse 侧冻结，依据 EXCHANGE v3 复核方案 (b)）
//
// 视角词表映射写死，禁止 rawValue 直转：
//   M7 .fixed ↔ M1 .follow（第三人称高位俯视）
//   M7 .first ↔ M1 .firstPerson
//   M7 .free  ↔ M1 .free
// zoom 做 isFinite 守卫：非有限倍率直接丢弃（v3 复核遗留联调项）。

/// 非隔离类：M7 InputController 经协议同步调用；内部以 assumeIsolated 访问 @MainActor 的 InputIntentBus
/// （调用方恒为主线程 HUD/键盘事件，隔离假设成立）。
final class InputIntentAdapter: M1InputIntentSink {
    private let bus: InputIntentBus

    init(bus: InputIntentBus) {
        self.bus = bus
    }

    static func cameraMode(from m7: M7CameraMode) -> CameraMode {
        switch m7 {
        case .fixed: return .follow
        case .first: return .firstPerson
        case .free: return .free
        }
    }

    static func m7Mode(from m1: CameraMode) -> M7CameraMode {
        switch m1 {
        case .follow: return .fixed
        case .firstPerson: return .first
        case .free: return .free
        }
    }

    static func hudMode(from m7: M7CameraMode) -> ManorCameraMode {
        switch m7 {
        case .first: return .first
        case .fixed: return .fixed
        case .free: return .free
        }
    }

    static func m7Mode(from hud: ManorCameraMode) -> M7CameraMode {
        switch hud {
        case .first: return .first
        case .fixed: return .fixed
        case .free: return .free
        }
    }

    /// M8 存档 view → M1 相机模式（初始视角以 M8 存档注入同步，v3 复核遗留项）
    static func cameraMode(fromSave view: ManorSaveState.ViewMode) -> CameraMode {
        switch view {
        case .fixed: return .follow
        case .first: return .firstPerson
        case .free: return .free
        }
    }

    static func saveView(from m1: CameraMode) -> ManorSaveState.ViewMode {
        switch m1 {
        case .follow: return .fixed
        case .firstPerson: return .first
        case .free: return .free
        }
    }

    func publishMove(dx: Double, dz: Double, run: Bool) {
        guard dx.isFinite, dz.isFinite else { return }
        MainActor.assumeIsolated { bus.publish(.move(MoveIntent(vector: SIMD2<Float>(Float(dx), Float(dz)), isRunning: run))) }
    }

    func publishLook(yawDelta: Double, pitchDelta: Double) {
        guard yawDelta.isFinite, pitchDelta.isFinite else { return }
        MainActor.assumeIsolated { bus.publish(.look(LookIntent(deltaX: Float(yawDelta), deltaY: Float(pitchDelta)))) }
    }

    func publishZoom(scale: Double) {
        guard scale.isFinite, scale > 0 else { return }
        MainActor.assumeIsolated { bus.publish(.zoom(ZoomIntent(scale: Float(scale)))) }
    }

    func publishJump(phase: M7JumpPhase) {
        MainActor.assumeIsolated { bus.publish(.jump(phase == .pressed ? .pressed : .released)) }
    }

    func publishInteract(targetNodeId: String?, kind: M7InteractKind) {
        MainActor.assumeIsolated { bus.publish(.interact(InteractIntent(targetNodeId: targetNodeId, kind: kind.rawValue))) }
    }

    func publishSwimVertical(deltaY: Double) {
        guard deltaY.isFinite else { return }
        MainActor.assumeIsolated { bus.publish(.swimVertical(Float(max(-1.0, min(1.0, deltaY))))) }
    }

    func publishCameraMode(_ mode: M7CameraMode) {
        MainActor.assumeIsolated { bus.publish(.cameraMode(Self.cameraMode(from: mode))) }
    }
}
