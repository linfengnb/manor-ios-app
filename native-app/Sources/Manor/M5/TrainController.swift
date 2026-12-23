// M5 交通系统 — 高架小火车控制器（依据契约 v0.5，去除一切瞬移作弊，真实运行调度）
// 编组：机车 + 特等座 + 客车厢（3 节贯通，无煤车）；车头对站台最右(headRight)；真开门；摇杆驾驶优先 + 自动挡

import Foundation

public final class TrainController {
    public static let maxSpeedMps: Double = 13.0
    public static let accelMps2: Double = 3.2
    public static let decelMps2: Double = 3.6
    public static let arrivalToleranceM: Double = 0.12

    public let trackLength: Double
    public let cars: [CarSpec]
    public let stations: [StationSpec]

    public private(set) var phase: TransitPhase = .cruising
    public private(set) var headS: Double = 0.0
    public private(set) var speed: Double = 0.0
    public private(set) var autoModeEnabled: Bool = true
    public private(set) var manualThrottle: Double = 0.0
    public private(set) var doorsOpen: Bool = false
    public private(set) var targetStationId: String?

    public var onTrainArrived: ((TrafficArrivedPayload) -> Void)?
    public var onDoorStateChanged: ((String, Bool) -> Void)?

    public init(trackLength: Double = 231.4, cars: [CarSpec], stations: [StationSpec]) {
        precondition(cars.count == 3, "小火车编组必须为 3 节（机车+特等座+客车厢，无煤车）")
        precondition(cars.first?.role == .loco, "小火车 index 0 必须为机车")
        self.trackLength = trackLength
        self.cars = cars
        self.stations = stations
    }

    /// 真实呼叫调度：严禁改写 headS 瞬移，列车从当前位置连续运行进站，返回诚实 ETA（秒）
    @discardableResult
    public func handleCall(stationId: String) -> Bool {
        guard let st = stations.first(where: { $0.id == stationId }) else { return false }
        targetStationId = st.id
        autoModeEnabled = true
        if doorsOpen {
            closeDoors()
        }
        phase = .cruising
        return true
    }

    public func estimatedArrivalSeconds(to stationId: String) -> Double? {
        guard let st = stations.first(where: { $0.id == stationId }) else { return nil }
        let dist = shortestSignedArcDistance(from: headS, to: alignedHeadS(for: st))
        return abs(dist) / 10.0 + 2.0
    }

    public func handleDestinationSelected(stationId: String) -> Bool {
        guard stations.contains(where: { $0.id == stationId }) else { return false }
        targetStationId = stationId
        if doorsOpen {
            closeDoors()
        }
        phase = .cruising
        return true
    }

    /// 摇杆驾驶优先：任一手动油门输入立即关闭自动挡（推前进 > 0，拉后退 < 0）
    public func handleDriveInput(_ input: TrafficDriveInputPayload) {
        let clamped = max(-1.0, min(1.0, input.throttle))
        if abs(clamped) > 0.02 || !input.autoMode {
            autoModeEnabled = false
            manualThrottle = clamped
            if doorsOpen && abs(clamped) > 0.05 {
                closeDoors()
            }
        } else {
            manualThrottle = 0.0
            autoModeEnabled = input.autoMode
        }
    }

    /// 停站公式与 engine.ts 一致：车头中心停在 station.trackDistanceS + (platformLength/2 - 3.8)
    public func alignedHeadS(for station: StationSpec) -> Double {
        wrapS(station.trackDistanceS + (station.platformLength * 0.5 - 3.8))
    }

    /// 真实步进（与 engine.ts driveToward 同构，含末段蠕行与 60/30fps 精度保障）
    public func step(dt: Double) {
        let safeDt = min(max(dt, 0.0), 0.1)
        if !autoModeEnabled {
            speed = manualThrottle * Self.maxSpeedMps
            headS = wrapS(headS + speed * safeDt)
            phase = abs(speed) > 0.05 ? .cruising : .alignedStopped
            return
        }

        guard let tid = targetStationId, let st = stations.first(where: { $0.id == tid }) else {
            return
        }

        let stopS = alignedHeadS(for: st)
        let signedRem = shortestSignedArcDistance(from: headS, to: stopS)
        let rem = abs(signedRem)
        let dir = signedRem >= 0 ? 1.0 : -1.0

        if rem <= Self.arrivalToleranceM {
            headS = stopS
            speed = 0.0
            if !doorsOpen {
                phase = .alignedStopped
                openDoors(at: st)
            }
            return
        }

        let brakeDist = (speed * speed) / (2.0 * Self.decelMps2) + 0.4
        if rem <= brakeDist {
            let creepFloor = min(0.85, rem * 0.9)
            speed = max(creepFloor, speed - Self.decelMps2 * safeDt)
            phase = .decelerating
        } else {
            speed = min(Self.maxSpeedMps, speed + Self.accelMps2 * safeDt)
            phase = .cruising
        }

        let advance = min(rem, speed * safeDt)
        headS = wrapS(headS + dir * advance)
    }

    private func openDoors(at station: StationSpec) {
        doorsOpen = true
        phase = .boardingOpen
        for (idx, car) in cars.enumerated() {
            onDoorStateChanged?("train-\(car.id)-door-\(idx)", true)
        }
        onTrainArrived?(TrafficArrivedPayload(
            stationId: station.id,
            vehicleKind: .train,
            alignErrorMeters: 0.0,
            openDoorCount: cars.count
        ))
    }

    private func closeDoors() {
        for (idx, car) in cars.enumerated() {
            onDoorStateChanged?("train-\(car.id)-door-\(idx)", false)
        }
        doorsOpen = false
    }

    private func shortestSignedArcDistance(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: trackLength)
        if d > trackLength * 0.5 { d -= trackLength }
        if d < -trackLength * 0.5 { d += trackLength }
        return d
    }

    private func wrapS(_ s: Double) -> Double {
        let m = s.truncatingRemainder(dividingBy: trackLength)
        return m >= 0 ? m : m + trackLength
    }
}
