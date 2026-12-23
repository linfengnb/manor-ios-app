import Foundation
import simd

// MARK: - 角色控制器（M6 占位实现，Muse 侧）
//
// M6 完整交付（主角模型/动画/鹦鹉）尚未落地；本占位实现只做位置积分：
// 消费 InputIntent.move/jump，按相机 yaw 旋转移动方向，重力 + 跳跃，
// 结果写入 CameraRig.targetPosition。碰撞求解待 M3/M6 碰撞网格到位后替换，
// 当前仅做庄园包围盒钳制，禁止穿墙由后续模块补齐（真机验收前不得宣称完成）。

@MainActor
final class CharacterController {
    private(set) var position = SIMD3<Float>(0, 0, 5)
    private(set) var yaw: Float = 0
    private var velocityY: Float = 0
    private var groundY: Float = 0
    private var currentMove: MoveIntent = .idle
    private var jumpQueued = false

    static let walkSpeed: Float = 3.2
    static let runSpeed: Float = 5.6
    static let gravity: Float = -18
    static let jumpVelocity: Float = 5.2

    func teleport(to newPosition: SIMD3<Float>, yaw newYaw: Float) {
        position = newPosition
        yaw = newYaw
        groundY = newPosition.y
        velocityY = 0
    }

    func consume(_ intent: InputIntent) {
        switch intent {
        case .move(let move):
            currentMove = move
        case .jump(let jump):
            if jump == .pressed { jumpQueued = true }
        case .look, .zoom, .interact, .swimVertical, .cameraMode:
            break
        }
    }

    func step(deltaTime: Float, cameraYaw: Float) {
        let dt = min(max(deltaTime, 0), 0.05)
        guard dt > 0 else { return }

        let forward = SIMD3<Float>(-sin(cameraYaw), 0, -cos(cameraYaw))
        let right = SIMD3<Float>(cos(cameraYaw), 0, -sin(cameraYaw))
        let speed = currentMove.isRunning ? Self.runSpeed : Self.walkSpeed
        var delta = (right * currentMove.vector.x + forward * currentMove.vector.y) * speed * dt
        delta.y = 0
        position += delta
        position.x = min(max(position.x, -160), 160)
        position.z = min(max(position.z, -160), 160)
        if currentMove.magnitude > 0.05 {
            yaw = atan2(-(right.x * currentMove.vector.x + forward.x * currentMove.vector.y),
                        -(right.z * currentMove.vector.x + forward.z * currentMove.vector.y))
        }

        if jumpQueued {
            jumpQueued = false
            if position.y <= groundY + 0.001 { velocityY = Self.jumpVelocity }
        }
        velocityY += Self.gravity * dt
        position.y += velocityY * dt
        if position.y < groundY {
            position.y = groundY
            velocityY = 0
        }
    }
}
