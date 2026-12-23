// M5 交通系统 — M1 真实 EventBus.swift 1:1 强类型绑定层（依据契约 v0.5）
// 严格对齐仓库根目录 EventBus.swift（v0.5，含 train 三事件 + metro 三事件 + arrived/door 四事件）

import Foundation

/// 将 M5 高架小火车与外圈地铁控制器 1:1 绑定到 M1 EventBus
public final class M5EventBusBridge {
    private let bus: EventBus
    private let train: TrainController
    private let metro: MetroController
    private var subscriptions: [EventBus.Subscription] = []

    public init(bus: EventBus, train: TrainController, metro: MetroController) {
        self.bus = bus
        self.train = train
        self.metro = metro
        bindAll()
    }

    deinit {
        unbindAll()
    }

    public func bindAll() {
        unbindAll()

        // 1. M5 发布到 EventBus：到站事件与车门开关事件
        train.onTrainArrived = { [weak self] payload in
            self?.bus.publishTrainArrived(TrainArrivedPayload(stationId: payload.stationId))
        }
        train.onDoorStateChanged = { [weak self] doorId, isOpen in
            if isOpen {
                self?.bus.publishDoorOpened(DoorStatePayload(doorId: doorId))
            } else {
                self?.bus.publishDoorClosed(DoorStatePayload(doorId: doorId))
            }
        }

        metro.onMetroArrived = { [weak self] payload in
            self?.bus.publishMetroArrived(MetroArrivedPayload(stationId: payload.stationId))
        }
        metro.onDoorStateChanged = { [weak self] doorId, isOpen in
            if isOpen {
                self?.bus.publishDoorOpened(DoorStatePayload(doorId: doorId))
            } else {
                self?.bus.publishDoorClosed(DoorStatePayload(doorId: doorId))
            }
        }

        // 2. M5 订阅来自 M7 / 站台面板的 6 个交通控制事件（契约 v0.5）
        subscriptions = [
            bus.subscribeTrainCall { [weak self] payload in
                _ = self?.train.handleCall(stationId: payload.stationId)
            },
            bus.subscribeTrainSelectStation { [weak self] payload in
                _ = self?.train.handleDestinationSelected(stationId: payload.destinationStationId)
            },
            bus.subscribeTrainDriveInput { [weak self] payload in
                let clampedThrottle = max(-1.0, min(1.0, payload.throttle))
                let clampedBrake = max(0.0, min(1.0, payload.brake))
                let effectiveThrottle = clampedBrake > 0.05 ? 0.0 : clampedThrottle
                self?.train.handleDriveInput(TrafficDriveInputPayload(
                    throttle: effectiveThrottle,
                    autoMode: payload.mode == "auto",
                    vehicleKind: .train
                ))
            },
            bus.subscribeMetroCall { [weak self] payload in
                _ = self?.metro.handleCall(stationId: payload.stationId)
            },
            bus.subscribeMetroDestinationSelected { [weak self] payload in
                _ = self?.metro.handleDestinationSelected(stationId: payload.destinationStationId)
            },
            bus.subscribeMetroDriveInput { [weak self] payload in
                let clampedThrottle = max(-1.0, min(1.0, payload.throttle))
                let clampedBrake = max(0.0, min(1.0, payload.brake))
                let effectiveThrottle = clampedBrake > 0.05 ? 0.0 : clampedThrottle
                self?.metro.handleDriveInput(TrafficDriveInputPayload(
                    throttle: effectiveThrottle,
                    autoMode: payload.mode == "auto",
                    vehicleKind: .metro
                ))
            },
        ]
    }

    public func unbindAll() {
        subscriptions.forEach { $0.cancel() }
        subscriptions.removeAll()
    }
}
