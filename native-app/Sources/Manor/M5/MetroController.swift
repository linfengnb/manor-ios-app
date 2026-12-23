// M5 交通系统 — 外圈地铁控制器（依据契约 v0.5 + station-data.json 真实数据）
// 五节全贯通(单节7.6m/节距8.15m/总长40.2m)；覆盖公式 |offset_i| <= L/2 - 0.9；
// 严禁呼叫瞬移；真实 driveToward 步进；显式收板->关门->发车时序；B2总站(hub)严禁作为目的地与呼叫站

import Foundation

public final class MetroController {
    public static let carLengthM: Double = 7.6
    public static let carPitchM: Double = 8.15
    public static let maxSpeedMps: Double = 13.0
    public static let accelMps2: Double = 3.2
    public static let decelMps2: Double = 3.6
    public static let arrivalToleranceM: Double = 0.12
    public static let b2ForbiddenZoneXRange: ClosedRange<Double> = -26.0...26.0
    public static let b2ForbiddenZoneZRange: ClosedRange<Double> = -8.0...8.0

    public let trackLength: Double
    public let cars: [CarSpec]          // 固定 5 节全贯通
    public let stations: [StationSpec]  // 固定 4 个真实物理站台（来自 station-data.json）
    public let namedStopToPlatform: [String: String]

    public private(set) var phase: TransitPhase = .cruising
    public private(set) var headS: Double = 0.0
    public private(set) var speed: Double = 0.0
    public private(set) var autoModeEnabled: Bool = true
    public private(set) var manualThrottle: Double = 0.0
    public private(set) var activeDoorCoverage: [DoorCoverageResult] = []
    public private(set) var boardingPlatesExtended: Bool = false
    public private(set) var doorsOpen: Bool = false
    public private(set) var targetStationId: String?
    public private(set) var sequenceLog: [String] = []

    public var onMetroArrived: ((TrafficArrivedPayload) -> Void)?
    public var onDoorStateChanged: ((String, Bool) -> Void)?

    public init(
        trackLength: Double = 231.4,
        cars: [CarSpec],
        stations: [StationSpec],
        namedStopToPlatform: [String: String] = [
            "southSM": "southSM",
            "englishSM": "houseEM", "houseEM": "houseEM", "gazeboM": "houseEM",
            "backSM": "backSM",
            "lakeSM": "lawnWM", "lawnWM": "lawnWM", "frenchSM": "lawnWM",
        ]
    ) {
        precondition(cars.count == 5, "地铁编组必须保持五节")
        precondition(stations.count == 4, "地铁物理站台必须为实际四站台")
        self.trackLength = trackLength
        self.cars = cars
        self.stations = stations
        self.namedStopToPlatform = namedStopToPlatform
    }

    /// 停站公式（对齐 engine.ts metroStopS）：车头中心停在 station.trackDistanceS + (L/2 - 3.8)
    public func alignedHeadS(for station: StationSpec) -> Double {
        wrapS(station.trackDistanceS + (station.platformLength * 0.5 - 3.8))
    }

    /// 覆盖公式（对齐 engine.ts metroCarCovered）：offset_i = (L/2 - 3.8) - i*8.15，|offset_i| <= L/2 - 0.9
    public func computeDoorCoverage(at station: StationSpec) -> [DoorCoverageResult] {
        let halfL = station.platformLength * 0.5
        let stopS = alignedHeadS(for: station)
        var results: [DoorCoverageResult] = []
        for (i, car) in cars.enumerated() {
            let offsetI = (halfL - 3.8) - Double(i) * Self.carPitchM
            let covered = abs(offsetI) <= (halfL - 0.9)
            let carCenterS = wrapS(stopS - Double(i) * Self.carPitchM)
            results.append(DoorCoverageResult(
                carId: car.id,
                doorIndex: i,
                worldS: carCenterS,
                coveredByPlatform: covered,
                boardingPlateExtended: covered && station.hasBoardingPlate
            ))
        }
        return results
    }

    /// 解析目的地/呼叫站：明确拒绝 B2 总站（hub），将 8 个命名站映射到 4 个真实物理站台
    public func resolvePlatform(for stopId: String) -> StationSpec? {
        if stopId == "hub" || stopId == "tp-metro-hub" { return nil }
        guard let pid = namedStopToPlatform[stopId] else { return nil }
        return stations.first(where: { $0.id == pid })
    }

    /// 真实呼叫：严禁改写 headS 瞬移，列车从当前位置真实连续运行进站
    @discardableResult
    public func handleCall(stationId: String) -> Bool {
        guard let st = resolvePlatform(for: stationId) else { return false }
        targetStationId = st.id
        autoModeEnabled = true
        if boardingPlatesExtended || doorsOpen {
            retractPlatesAndCloseDoors()
        }
        phase = .cruising
        return true
    }

    @discardableResult
    public func handleDestinationSelected(stationId: String) -> Bool {
        guard let st = resolvePlatform(for: stationId) else { return false }
        targetStationId = st.id
        if boardingPlatesExtended || doorsOpen {
            retractPlatesAndCloseDoors()
        }
        phase = .cruising
        return true
    }

    public func handleDriveInput(_ input: TrafficDriveInputPayload) {
        let clamped = max(-1.0, min(1.0, input.throttle))
        if abs(clamped) > 0.02 || !input.autoMode {
            autoModeEnabled = false
            manualThrottle = clamped
            if (boardingPlatesExtended || doorsOpen) && abs(clamped) > 0.05 {
                retractPlatesAndCloseDoors()
            }
        } else {
            manualThrottle = 0.0
            autoModeEnabled = input.autoMode
        }
    }

    /// 真实步进（与 engine.ts driveToward 同构，支持 60fps / 30fps 省电档高精度停稳）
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
                arriveAndOpen(at: st)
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

    /// 显式到站时序：alignedStopped -> openCoveredDoors -> extendBoardingPlates -> metro.arrived
    public func arriveAndOpen(at station: StationSpec) {
        headS = alignedHeadS(for: station)
        speed = 0.0
        phase = .alignedStopped
        sequenceLog.append("alignedStopped")

        let coverage = computeDoorCoverage(at: station)
        activeDoorCoverage = coverage
        phase = .openingDoors
        doorsOpen = true
        for item in coverage where item.coveredByPlatform {
            onDoorStateChanged?("metro-\(item.carId)-door-\(item.doorIndex)", true)
        }
        sequenceLog.append("openCoveredDoors")

        boardingPlatesExtended = station.hasBoardingPlate
        phase = .boardingOpen
        sequenceLog.append("extendBoardingPlates")

        onMetroArrived?(TrafficArrivedPayload(
            stationId: station.id,
            vehicleKind: .metro,
            alignErrorMeters: 0.0,
            openDoorCount: coverage.filter(\.coveredByPlatform).count
        ))
    }

    /// 显式发车时序：retractBoardingPlates -> closeDoors -> departing
    public func retractPlatesAndCloseDoors() {
        if boardingPlatesExtended {
            boardingPlatesExtended = false
            sequenceLog.append("retractBoardingPlates")
        }
        if doorsOpen {
            for item in activeDoorCoverage where item.coveredByPlatform {
                onDoorStateChanged?("metro-\(item.carId)-door-\(item.doorIndex)", false)
            }
            doorsOpen = false
            activeDoorCoverage = []
            sequenceLog.append("closeDoors")
        }
        phase = .cruising
        sequenceLog.append("departing")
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
