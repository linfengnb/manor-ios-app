// M7 交互、传送与 UI — M1 真实 EventBus.swift 1:1 强类型绑定层（依据契约 v0.5，严审 R3 全量补齐）

import Foundation

public final class M7EventBusBridge {
    private let bus: EventBus
    private var subscriptions: [EventBus.Subscription] = []

    public init(bus: EventBus) {
        self.bus = bus
    }

    // MARK: - M7 发布到 M1 / M3 / M4 / M5

    public func publishTeleport(teleportId: String) {
        bus.publishTeleportRequest(TeleportRequestPayload(teleportId: teleportId))
    }

    public func publishRemoteTV(action: String, channelId: String? = nil, value: Double? = nil) {
        let clampedVal = value.map { max(0.0, min(1.0, $0)) }
        bus.publishRemoteTV(RemoteTVPayload(action: action, channelId: channelId, value: clampedVal))
    }

    public func publishRemoteCurtain(curtainId: String, action: String, openness: Double? = nil) {
        let clamped = openness.map { max(0.0, min(1.0, $0)) }
        bus.publishRemoteCurtain(RemoteCurtainPayload(curtainId: curtainId, action: action, openness: clamped))
    }

    public func publishRemoteLight(lightId: String, action: String, brightness: Double? = nil, colorHex: String? = nil) {
        let clamped = brightness.map { max(0.0, min(1.0, $0)) }
        bus.publishRemoteLight(RemoteLightPayload(lightId: lightId, action: action, brightness: clamped, colorHex: colorHex))
    }

    public func publishTrainCall(stationId: String, source: String = "panel") {
        bus.publishTrainCall(TrainCallPayload(stationId: stationId, source: source))
    }

    public func publishTrainSelectStation(stationId: String, destinationStationId: String) {
        bus.publishTrainSelectStation(TrainSelectStationPayload(stationId: stationId, destinationStationId: destinationStationId))
    }

    public func publishTrainDriveInput(mode: String, throttle: Double, brake: Double = 0.0, horn: Bool = false) {
        bus.publishTrainDriveInput(TrainDriveInputPayload(
            mode: mode,
            throttle: max(-1.0, min(1.0, throttle)),
            brake: max(0.0, min(1.0, brake)),
            horn: horn
        ))
    }

    public func publishMetroCall(stationId: String, source: String = "panel") {
        bus.publishMetroCall(MetroCallPayload(stationId: stationId, source: source))
    }

    public func publishMetroDestinationSelected(stationId: String, destinationStationId: String) {
        bus.publishMetroDestinationSelected(MetroDestinationSelectedPayload(
            stationId: stationId,
            destinationStationId: destinationStationId
        ))
    }

    public func publishMetroDriveInput(mode: String, throttle: Double, brake: Double = 0.0, horn: Bool = false) {
        bus.publishMetroDriveInput(MetroDriveInputPayload(
            mode: mode,
            throttle: max(-1.0, min(1.0, throttle)),
            brake: max(0.0, min(1.0, brake)),
            horn: horn
        ))
    }

    // MARK: - M7 全量订阅来自 M1 / M4 / M5 / M8 / M9 的回调（严审 R3 补齐 swim/elevator/door/perf）

    public func bindListeners(
        onSceneLoaded: @escaping (String) -> Void,
        onDoorOpened: @escaping (String) -> Void,
        onDoorClosed: @escaping (String) -> Void,
        onElevatorArrived: @escaping (String, ManorFloor) -> Void,
        onTrainArrived: @escaping (String) -> Void,
        onMetroArrived: @escaping (String) -> Void,
        onSwimStateChanged: @escaping (Bool) -> Void,
        onStateChanged: @escaping ([String]) -> Void,
        onPerfSample: @escaping (Double, Int) -> Void,
        onUpdateAvailable: @escaping (String) -> Void,
        onUpdateApplied: @escaping (String) -> Void,
        onUpdateFailed: @escaping (String, String, String) -> Void
    ) {
        subscriptions = [
            bus.subscribeSceneLoaded { onSceneLoaded($0.sceneId) },
            bus.subscribeDoorOpened { onDoorOpened($0.doorId) },
            bus.subscribeDoorClosed { onDoorClosed($0.doorId) },
            bus.subscribeElevatorArrived { onElevatorArrived($0.elevatorId, $0.floor) },
            bus.subscribeTrainArrived { onTrainArrived($0.stationId) },
            bus.subscribeMetroArrived { onMetroArrived($0.stationId) },
            bus.subscribeSwimState { onSwimStateChanged($0.inWater) },
            bus.subscribeStateChanged { onStateChanged($0.changedFields) },
            bus.subscribePerfSample { onPerfSample($0.fps, $0.residentBytes) },
            bus.subscribeUpdateAvailable { onUpdateAvailable($0.resourceVersion) },
            bus.subscribeUpdateApplied { onUpdateApplied($0.resourceVersion) },
            bus.subscribeUpdateFailed { onUpdateFailed($0.resourceVersion, $0.errorCode, $0.message) },
        ]
    }
}
