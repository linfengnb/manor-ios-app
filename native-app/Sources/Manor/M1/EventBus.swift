import Foundation
import Combine

// MARK: - 事件总线（契约 §5 + v0.3 增补）
//
// 命名规则：模块.事件，载荷为结构体，禁止直接跨模块调用内部方法。
// 本文件提供类型安全发布/订阅 API，全部事件签名与契约 §5 表及 §7.4 载荷校验对齐，
// 并包含 v0.3 增补：train.call / train.selectStation / train.driveInput、
// remote.tv / remote.curtain / remote.light、update.failed。
//
// 线程约定：publish 可在任意线程调用，订阅回调在发布线程同步执行；
// UI 相关订阅方应自行切回 MainActor（AppState 示例已做）。

/// 楼层枚举（契约 §7.1 teleportPoints[].floor / §7.4 elevator.arrived）
public enum ManorFloor: String, Codable, CaseIterable, Sendable {
    case b2 = "B2"
    case b1 = "B1"
    case f1 = "F1"
    case f2 = "F2"
    case f3 = "F3"
    case f4 = "F4"
    case out = "OUT"

    /// 按 y 坐标推算楼层（与 position 不一致时以 position 为准并报警告，契约 §7.1）
    static func inferred(fromY y: Float) -> ManorFloor {
        switch y {
        case ..<(-6): return .b2
        case ..<(-3): return .b1
        case ..<3: return .f1
        case ..<6: return .f2
        case ..<9: return .f3
        default: return .f4
        }
    }
}

// MARK: - 载荷结构体（§7.4 逐项对齐）

struct SceneLoadedPayload: Sendable { let sceneId: String }
struct TeleportRequestPayload: Sendable { let teleportId: String }
struct DoorStatePayload: Sendable { let doorId: String }
struct ElevatorArrivedPayload: Sendable { let elevatorId: String; let floor: ManorFloor }
struct TrainArrivedPayload: Sendable { let stationId: String }
struct MetroArrivedPayload: Sendable { let stationId: String }
struct SwimStatePayload: Sendable { let inWater: Bool }
struct StateChangedPayload: Sendable { let changedFields: [String] }
struct UpdatePayload: Sendable { let resourceVersion: String }
struct UpdateFailedPayload: Sendable { let resourceVersion: String; let errorCode: String; let message: String }
struct PerfSamplePayload: Sendable { let fps: Double; let residentBytes: Int }

// v0.3 增补：列车呼叫 / 选站 / 驾驶输入（M5 消费，M7 遥控/面板发布）
struct TrainCallPayload: Sendable {
    let stationId: String
    /// 呼叫来源：rail-side（轨道边一键呼叫）/ panel（面板）/ remote（遥控）
    let source: String
}
struct TrainSelectStationPayload: Sendable {
    let stationId: String
    let destinationStationId: String
}
struct TrainDriveInputPayload: Sendable {
    /// 驾驶模式：auto（自动）/ manual（手动驾驶）
    let mode: String
    /// 油门 -1...1（手动模式有效）
    let throttle: Double
    /// 制动 0...1
    let brake: Double
    /// 是否鸣笛
    let horn: Bool
}

// v0.5 增补：地铁呼叫 / 选站 / 驾驶输入（M5 消费，M7 面板发布）
struct MetroCallPayload: Sendable {
    let stationId: String
    /// 呼叫来源：panel（本站台面板）/ remote（遥控）
    let source: String
}
struct MetroDestinationSelectedPayload: Sendable {
    let stationId: String
    let destinationStationId: String
}
struct MetroDriveInputPayload: Sendable {
    /// 驾驶模式：auto（自动）/ manual（手动驾驶）
    let mode: String
    /// 油门 -1...1（手动模式有效，推前进拉后退）
    let throttle: Double
    /// 制动 0...1
    let brake: Double
    /// 是否鸣笛
    let horn: Bool
}

// v0.3 增补：遥控器（电视 / 窗帘 / 灯光，M7 发布，M3/M4 消费）
struct RemoteTVPayload: Sendable {
    /// power / play / pause / channelNext / channelPrev / volumeUp / volumeDown / selectChannel
    let action: String
    /// selectChannel 时的频道 id，其余为 nil
    let channelId: String?
    /// 音量类动作的增量或绝对值（0...1），其余为 nil
    let value: Double?
}
struct RemoteCurtainPayload: Sendable {
    let curtainId: String
    /// open / close / toggle / setOpenness
    let action: String
    /// setOpenness 时的开合度 0...1
    let openness: Double?
}
struct RemoteLightPayload: Sendable {
    let lightId: String
    /// on / off / toggle / setBrightness / setColor
    let action: String
    /// setBrightness 时的亮度 0...1；setColor 时忽略
    let brightness: Double?
    /// setColor 时的 #RRGGBB，其余为 nil
    let colorHex: String?
}

/// 事件标识（日志与调试用，字符串与契约 §5 事件名逐字一致）
enum ManorEventName: String, Sendable {
    case sceneLoaded = "scene.loaded"
    case teleportRequest = "teleport.request"
    case doorOpened = "door.opened"
    case doorClosed = "door.closed"
    case elevatorArrived = "elevator.arrived"
    case trainArrived = "train.arrived"
    case metroArrived = "metro.arrived"
    case playerSwimState = "player.swimState"
    case stateChanged = "state.changed"
    case updateAvailable = "update.available"
    case updateApplied = "update.applied"
    case updateFailed = "update.failed"
    case perfSample = "perf.sample"
    case trainCall = "train.call"
    // v0.5 统一命名：登记名 train.destinationSelected（Swift API 名保留 trainSelectStation）
    case trainSelectStation = "train.destinationSelected"
    case trainDriveInput = "train.driveInput"
    // v0.5 增补：地铁呼叫 / 选站 / 驾驶输入
    case metroCall = "metro.call"
    case metroDestinationSelected = "metro.destinationSelected"
    case metroDriveInput = "metro.driveInput"
    case remoteTV = "remote.tv"
    case remoteCurtain = "remote.curtain"
    case remoteLight = "remote.light"
}

// MARK: - EventBus

public
final class EventBus: ObservableObject, @unchecked Sendable {
    /// 订阅句柄：持有期间订阅有效，释放即退订（RAII）
    final class Subscription {
        private let onCancel: () -> Void
        private var cancelled = false
        init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }
        func cancel() {
            guard !cancelled else { return }
            cancelled = true
            onCancel()
        }
        deinit { cancel() }
    }

    private let lock = NSLock()
    private var nextId: UInt64 = 0

    private var sceneLoadedHandlers: [UInt64: (SceneLoadedPayload) -> Void] = [:]
    private var teleportRequestHandlers: [UInt64: (TeleportRequestPayload) -> Void] = [:]
    private var doorOpenedHandlers: [UInt64: (DoorStatePayload) -> Void] = [:]
    private var doorClosedHandlers: [UInt64: (DoorStatePayload) -> Void] = [:]
    private var elevatorArrivedHandlers: [UInt64: (ElevatorArrivedPayload) -> Void] = [:]
    private var trainArrivedHandlers: [UInt64: (TrainArrivedPayload) -> Void] = [:]
    private var metroArrivedHandlers: [UInt64: (MetroArrivedPayload) -> Void] = [:]
    private var swimStateHandlers: [UInt64: (SwimStatePayload) -> Void] = [:]
    private var stateChangedHandlers: [UInt64: (StateChangedPayload) -> Void] = [:]
    private var updateAvailableHandlers: [UInt64: (UpdatePayload) -> Void] = [:]
    private var updateAppliedHandlers: [UInt64: (UpdatePayload) -> Void] = [:]
    private var updateFailedHandlers: [UInt64: (UpdateFailedPayload) -> Void] = [:]
    private var perfSampleHandlers: [UInt64: (PerfSamplePayload) -> Void] = [:]
    private var trainCallHandlers: [UInt64: (TrainCallPayload) -> Void] = [:]
    private var trainSelectStationHandlers: [UInt64: (TrainSelectStationPayload) -> Void] = [:]
    private var trainDriveInputHandlers: [UInt64: (TrainDriveInputPayload) -> Void] = [:]
    private var metroCallHandlers: [UInt64: (MetroCallPayload) -> Void] = [:]
    private var metroDestinationSelectedHandlers: [UInt64: (MetroDestinationSelectedPayload) -> Void] = [:]
    private var metroDriveInputHandlers: [UInt64: (MetroDriveInputPayload) -> Void] = [:]
    private var remoteTVHandlers: [UInt64: (RemoteTVPayload) -> Void] = [:]
    private var remoteCurtainHandlers: [UInt64: (RemoteCurtainPayload) -> Void] = [:]
    private var remoteLightHandlers: [UInt64: (RemoteLightPayload) -> Void] = [:]

    /// 最近一次事件名（调试/日志）
    @Published private(set) var lastEventName: String = ""

    private func makeId() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        nextId &+= 1
        return nextId
    }

    private func note(_ name: ManorEventName) {
        DispatchQueue.main.async { [weak self] in
            self?.lastEventName = name.rawValue
        }
    }

    // MARK: scene.loaded（M1 发布）

    func publishSceneLoaded(_ payload: SceneLoadedPayload) {
        note(.sceneLoaded)
        lock.lock(); let handlers = Array(sceneLoadedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeSceneLoaded(_ handler: @escaping (SceneLoadedPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); sceneLoadedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.sceneLoadedHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: teleport.request（M7 发布，M1 执行）

    func publishTeleportRequest(_ payload: TeleportRequestPayload) {
        note(.teleportRequest)
        lock.lock(); let handlers = Array(teleportRequestHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeTeleportRequest(_ handler: @escaping (TeleportRequestPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); teleportRequestHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.teleportRequestHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: door.opened / door.closed（M3 发布）

    func publishDoorOpened(_ payload: DoorStatePayload) {
        note(.doorOpened)
        lock.lock(); let handlers = Array(doorOpenedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeDoorOpened(_ handler: @escaping (DoorStatePayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); doorOpenedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.doorOpenedHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishDoorClosed(_ payload: DoorStatePayload) {
        note(.doorClosed)
        lock.lock(); let handlers = Array(doorClosedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeDoorClosed(_ handler: @escaping (DoorStatePayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); doorClosedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.doorClosedHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: elevator.arrived（M3/M5 发布）

    func publishElevatorArrived(_ payload: ElevatorArrivedPayload) {
        note(.elevatorArrived)
        lock.lock(); let handlers = Array(elevatorArrivedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeElevatorArrived(_ handler: @escaping (ElevatorArrivedPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); elevatorArrivedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.elevatorArrivedHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: train.arrived / metro.arrived（M5 发布）

    func publishTrainArrived(_ payload: TrainArrivedPayload) {
        note(.trainArrived)
        lock.lock(); let handlers = Array(trainArrivedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeTrainArrived(_ handler: @escaping (TrainArrivedPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); trainArrivedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.trainArrivedHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishMetroArrived(_ payload: MetroArrivedPayload) {
        note(.metroArrived)
        lock.lock(); let handlers = Array(metroArrivedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeMetroArrived(_ handler: @escaping (MetroArrivedPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); metroArrivedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.metroArrivedHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: player.swimState（M4/M6 发布）

    func publishSwimState(_ payload: SwimStatePayload) {
        note(.playerSwimState)
        lock.lock(); let handlers = Array(swimStateHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeSwimState(_ handler: @escaping (SwimStatePayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); swimStateHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.swimStateHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: state.changed（M8 发布）

    func publishStateChanged(_ payload: StateChangedPayload) {
        note(.stateChanged)
        lock.lock(); let handlers = Array(stateChangedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeStateChanged(_ handler: @escaping (StateChangedPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); stateChangedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.stateChangedHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: update.available / applied / failed（M9 发布；failed 为 v0.3 增补）

    func publishUpdateAvailable(_ payload: UpdatePayload) {
        note(.updateAvailable)
        lock.lock(); let handlers = Array(updateAvailableHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeUpdateAvailable(_ handler: @escaping (UpdatePayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); updateAvailableHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.updateAvailableHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishUpdateApplied(_ payload: UpdatePayload) {
        note(.updateApplied)
        lock.lock(); let handlers = Array(updateAppliedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeUpdateApplied(_ handler: @escaping (UpdatePayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); updateAppliedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.updateAppliedHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishUpdateFailed(_ payload: UpdateFailedPayload) {
        note(.updateFailed)
        lock.lock(); let handlers = Array(updateFailedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeUpdateFailed(_ handler: @escaping (UpdateFailedPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); updateFailedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.updateFailedHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: perf.sample（M10 口径，M1 发布；每秒最多 1 次节流由 MemoryMonitor 保证）

    func publishPerfSample(_ payload: PerfSamplePayload) {
        note(.perfSample)
        lock.lock(); let handlers = Array(perfSampleHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribePerfSample(_ handler: @escaping (PerfSamplePayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); perfSampleHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.perfSampleHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: train.call / selectStation / driveInput（v0.3 增补）

    func publishTrainCall(_ payload: TrainCallPayload) {
        note(.trainCall)
        lock.lock(); let handlers = Array(trainCallHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeTrainCall(_ handler: @escaping (TrainCallPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); trainCallHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.trainCallHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishTrainSelectStation(_ payload: TrainSelectStationPayload) {
        note(.trainSelectStation)
        lock.lock(); let handlers = Array(trainSelectStationHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeTrainSelectStation(_ handler: @escaping (TrainSelectStationPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); trainSelectStationHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.trainSelectStationHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishTrainDriveInput(_ payload: TrainDriveInputPayload) {
        note(.trainDriveInput)
        lock.lock(); let handlers = Array(trainDriveInputHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeTrainDriveInput(_ handler: @escaping (TrainDriveInputPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); trainDriveInputHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.trainDriveInputHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: metro.call / destinationSelected / driveInput（v0.5 增补）

    func publishMetroCall(_ payload: MetroCallPayload) {
        note(.metroCall)
        lock.lock(); let handlers = Array(metroCallHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeMetroCall(_ handler: @escaping (MetroCallPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); metroCallHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.metroCallHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishMetroDestinationSelected(_ payload: MetroDestinationSelectedPayload) {
        note(.metroDestinationSelected)
        lock.lock(); let handlers = Array(metroDestinationSelectedHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeMetroDestinationSelected(_ handler: @escaping (MetroDestinationSelectedPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); metroDestinationSelectedHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.metroDestinationSelectedHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishMetroDriveInput(_ payload: MetroDriveInputPayload) {
        note(.metroDriveInput)
        lock.lock(); let handlers = Array(metroDriveInputHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeMetroDriveInput(_ handler: @escaping (MetroDriveInputPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); metroDriveInputHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.metroDriveInputHandlers[id] = nil; self?.lock.unlock()
        }
    }

    // MARK: remote.tv / curtain / light（v0.3 增补）

    func publishRemoteTV(_ payload: RemoteTVPayload) {
        note(.remoteTV)
        lock.lock(); let handlers = Array(remoteTVHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeRemoteTV(_ handler: @escaping (RemoteTVPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); remoteTVHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.remoteTVHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishRemoteCurtain(_ payload: RemoteCurtainPayload) {
        note(.remoteCurtain)
        lock.lock(); let handlers = Array(remoteCurtainHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeRemoteCurtain(_ handler: @escaping (RemoteCurtainPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); remoteCurtainHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.remoteCurtainHandlers[id] = nil; self?.lock.unlock()
        }
    }
    func publishRemoteLight(_ payload: RemoteLightPayload) {
        note(.remoteLight)
        lock.lock(); let handlers = Array(remoteLightHandlers.values); lock.unlock()
        handlers.forEach { $0(payload) }
    }
    func subscribeRemoteLight(_ handler: @escaping (RemoteLightPayload) -> Void) -> Subscription {
        let id = makeId()
        lock.lock(); remoteLightHandlers[id] = handler; lock.unlock()
        return Subscription { [weak self] in
            self?.lock.lock(); self?.remoteLightHandlers[id] = nil; self?.lock.unlock()
        }
    }
}
