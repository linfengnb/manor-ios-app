import Foundation

// MARK: - M5 站台/编组规格装配（数据来自 station-data.json，Muse 下发真实数据包）
//
// 地铁：4 个物理站台（physicalPlatforms），五节编组（单节 7.6m，车门在车厢中心）。
// 小火车：3 节（机车+特等座+客车厢），站台沿用同一环线弧长坐标、headRight 对位、
// 轨道高程 y=4.64（station-data railReference_forContrast）。小火车独立站台表待 M2
// 轨道数据细化后替换，此处以同环四站占位并在 EXCHANGE 登记。

enum StationSpecLoader {
    private struct StationDataFile: Decodable {
        struct Platform: Decodable {
            let platformId: String
            let name: String
            let platformY: Double
            let platformLengthM: Double
            let platformCentreS: Double
        }
        let physicalPlatforms: [Platform]
    }

    static func metroStations() -> [StationSpec] {
        if let specs = loadFromBundle() { return specs }
        return fallbackMetroStations
    }

    static func metroCars() -> [CarSpec] {
        (0..<5).map { i in
            CarSpec(id: "metro-car-\(i)", role: i == 0 ? .head : .coach, length: 7.6,
                    doorOffsetsFromCarCenter: [0], walkThroughFront: i > 0, walkThroughRear: i < 4)
        }
    }

    static func trainCars() -> [CarSpec] {
        [
            CarSpec(id: "train-loco", role: .loco, length: 7.6,
                    doorOffsetsFromCarCenter: [], walkThroughFront: false, walkThroughRear: true),
            CarSpec(id: "train-premium", role: .premium, length: 7.6,
                    doorOffsetsFromCarCenter: [0], walkThroughFront: true, walkThroughRear: true),
            CarSpec(id: "train-coach", role: .coach, length: 7.6,
                    doorOffsetsFromCarCenter: [0], walkThroughFront: true, walkThroughRear: false),
        ]
    }

    static func trainStations() -> [StationSpec] {
        metroStations().map { s in
            StationSpec(id: "rail-\(s.id)", name: s.name, vehicleKind: .train,
                        trackDistanceS: s.trackDistanceS, platformLength: s.platformLength,
                        alignRule: .headRight, alignTolerance: 0.15, floorY: 4.64,
                        elevatorIds: s.elevatorIds, stairIds: s.stairIds, hasBoardingPlate: false)
        }
    }

    private static func loadFromBundle() -> [StationSpec]? {
        guard let url = Bundle.main.url(forResource: "station-data", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(StationDataFile.self, from: data),
              file.physicalPlatforms.count == 4 else { return nil }
        return file.physicalPlatforms.map { p in
            StationSpec(id: p.platformId, name: p.name, vehicleKind: .metro,
                        trackDistanceS: p.platformCentreS, platformLength: p.platformLengthM,
                        alignRule: .headLeft, alignTolerance: 0.15, floorY: p.platformY,
                        elevatorIds: ["\(p.platformId)-lift-a", "\(p.platformId)-lift-b"],
                        stairIds: ["\(p.platformId)-stair-a", "\(p.platformId)-stair-b"],
                        hasBoardingPlate: true)
        }
    }

    /// bundle 缺失时的兜底（与 station-data.json 四站台同值：26/26/38/38m）
    static let fallbackMetroStations: [StationSpec] = [
        StationSpec(id: "southSM", name: "南大站", vehicleKind: .metro, trackDistanceS: 0,
                    platformLength: 26, alignRule: .headLeft, alignTolerance: 0.15, floorY: -7,
                    elevatorIds: ["southSM-lift-a", "southSM-lift-b"],
                    stairIds: ["southSM-stair-a", "southSM-stair-b"], hasBoardingPlate: true),
        StationSpec(id: "houseEM", name: "主楼东站", vehicleKind: .metro, trackDistanceS: 62.01,
                    platformLength: 38, alignRule: .headLeft, alignTolerance: 0.15, floorY: -7,
                    elevatorIds: ["houseEM-lift-a", "houseEM-lift-b"],
                    stairIds: ["houseEM-stair-a", "houseEM-stair-b"], hasBoardingPlate: true),
        StationSpec(id: "backSM", name: "后花园站", vehicleKind: .metro, trackDistanceS: 115.7,
                    platformLength: 26, alignRule: .headLeft, alignTolerance: 0.15, floorY: -7,
                    elevatorIds: ["backSM-lift-a", "backSM-lift-b"],
                    stairIds: ["backSM-stair-a", "backSM-stair-b"], hasBoardingPlate: true),
        StationSpec(id: "lawnWM", name: "广场西站", vehicleKind: .metro, trackDistanceS: 171.63,
                    platformLength: 38, alignRule: .headLeft, alignTolerance: 0.15, floorY: -7,
                    elevatorIds: ["lawnWM-lift-a", "lawnWM-lift-b"],
                    stairIds: ["lawnWM-stair-a", "lawnWM-stair-b"], hasBoardingPlate: true),
    ]
}
