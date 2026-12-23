import Foundation
import simd
import Combine

// MARK: - 输入意图接口（M1 提供签名，M7 交互层生产，M6 角色层消费）
//
// 意图枚举：move / look / zoom / jump / interact。
// M7 把摇杆/手势/按钮翻译成 InputIntent 发布；M1 相机与 M6 角色控制器订阅消费。
// 手势语义写死：单指滑=look、双指捏合=zoom（见 CameraRig），意图层不做合并判断。

/// 移动意图：摇杆向量（x=右，y=前），已归一化到单位圆内；magnitude 0...1
struct MoveIntent: Sendable {
    var vector: SIMD2<Float>
    var magnitude: Float
    /// 是否奔跑（摇杆推满或奔跑键）
    var isRunning: Bool

    static let idle = MoveIntent(vector: .zero, magnitude: 0, isRunning: false)

    init(vector: SIMD2<Float>, isRunning: Bool = false) {
        let length = simd_length(vector)
        if length > 1 {
            self.vector = vector / length
            self.magnitude = 1
        } else {
            self.vector = vector
            self.magnitude = length
        }
        self.isRunning = isRunning || length > 0.92
    }
}

/// 视角意图：单指滑位移（点），只转视角
struct LookIntent: Sendable {
    var deltaX: Float
    var deltaY: Float
}

/// 缩放意图：捏合倍率（>1 拉近），只缩放
struct ZoomIntent: Sendable {
    var scale: Float
}

/// 跳跃意图：按下/松开（长按高度由 M6 角色控制器解释）
enum JumpIntent: Sendable {
    case pressed
    case released
}

/// 互动意图：点按互动键或点选目标
struct InteractIntent: Sendable {
    /// 目标实体/节点 id（点选时）；纯按键互动时为 nil，由 M6 按最近可互动目标解析
    var targetNodeId: String?
    /// 互动类型：talk（对话）/ use（使用）/ open（开门）/ sit（坐下）/ generic
    var kind: String
}

/// 统一输入意图（M7 → M1/M6 的唯一通道）
enum InputIntent: Sendable {
    case move(MoveIntent)
    case look(LookIntent)
    case zoom(ZoomIntent)
    case jump(JumpIntent)
    case interact(InteractIntent)
    /// 游泳上浮/下潜（player.swimState 为真时 M7 显示按钮后发出）
    case swimVertical(Float)
    /// 相机模式切换（M7 设置/快捷键）
    case cameraMode(CameraMode)
}

/// 意图发布/订阅口（与 EventBus 分离：意图为高频流，不走事件总线日志）
@MainActor
final class InputIntentBus: ObservableObject {
    private var handlers: [UUID: (InputIntent) -> Void] = [:]

    /// 当前移动意图（角色控制器每帧读取，避免逐帧回调开销）
    @Published private(set) var currentMove: MoveIntent = .idle
    @Published private(set) var jumpHeld = false

    @discardableResult
    func subscribe(_ handler: @escaping (InputIntent) -> Void) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    func unsubscribe(_ id: UUID) {
        handlers[id] = nil
    }

    func publish(_ intent: InputIntent) {
        switch intent {
        case .move(let move):
            currentMove = move
        case .jump(let jump):
            jumpHeld = jump == .pressed
        default:
            break
        }
        for handler in handlers.values {
            handler(intent)
        }
    }

    /// 便捷发布（M7 摇杆每帧调用）
    func publishMove(x: Float, y: Float) {
        publish(.move(MoveIntent(vector: SIMD2<Float>(x, y))))
    }
}

// MARK: - M1 侧消费适配（相机接意图）

extension CameraRig {
    /// 把输入意图应用到相机（M7 联调时由 AppState 订阅转发）
    func consume(_ intent: InputIntent) {
        switch intent {
        case .look(let look):
            applyLookDrag(deltaX: look.deltaX, deltaY: look.deltaY)
        case .zoom(let zoom):
            applyPinchZoom(scale: zoom.scale)
        case .cameraMode(let mode):
            setMode(mode)
        case .move, .jump, .interact, .swimVertical:
            break // 角色侧意图，相机不消费
        }
    }
}
