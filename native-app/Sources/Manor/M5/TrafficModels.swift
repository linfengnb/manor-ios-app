// M5 交通系统 — 数据模型与契约 v0.4 事件定义
// 依据契约 v0.4；基线 live v38 + 第 42 轮定版口径（地铁五节贯通、列车可长于站台、仅站台覆盖车门上下车、B2 总站不接轨）

import Foundation

public enum VehicleKind: String, Codable, Sendable {
    case train
    case metro
}

public enum CarRole: String, Codable, Sendable {
    case loco      // 小火车豪华蒸汽机车（黑绿金/铜金烟囱/红排障器/皇冠徽记）
    case premium   // 小火车特等座车厢
    case head      // 地铁标准车头
    case coach     // 客车厢（严禁出现 coal 煤车）
}

public enum PlatformAlignRule: String, Codable, Sendable {
    case headRight // 小火车：停稳时车头对齐站台最右侧
    case headLeft  // 地铁：停稳时车头对齐站台最左侧
}

public enum TransitPhase: String, Codable, Sendable {
    case cruising
    case decelerating
    case alignedStopped
    case openingDoors
    case boardingOpen
    case closingDoors
    case departing
}

public struct CarSpec: Codable, Sendable, Identifiable {
    public let id: String
    public let role: CarRole
    public let length: Double
    public let doorOffsetsFromCarCenter: [Double] // 车门相对本节车厢中心的纵向偏移(m)
    public let walkThroughFront: Bool
    public let walkThroughRear: Bool
}

public struct StationSpec: Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let vehicleKind: VehicleKind
    public let trackDistanceS: Double       // 站台中心沿轨道弧长(m)
    public let platformLength: Double       // 站台有效长度(m)
    public let alignRule: PlatformAlignRule
    public let alignTolerance: Double       // 对位允许误差(m)，默认 0.15
    public let floorY: Double
    public let elevatorIds: [String]        // 两侧两梯，长度恒为 2，严禁中间电梯
    public let stairIds: [String]           // 双楼梯，长度恒为 2
    public let hasBoardingPlate: Bool       // 地铁 true，小火车 false
}

public struct DoorCoverageResult: Codable, Sendable {
    public let carId: String
    public let doorIndex: Int
    public let worldS: Double
    public let coveredByPlatform: Bool
    public let boardingPlateExtended: Bool
}

// MARK: - 契约 v0.4 交通事件载荷
public struct TrafficCallPayload: Codable, Sendable {
    public let stationId: String
    public let vehicleKind: VehicleKind
}

public struct TrafficDestinationPayload: Codable, Sendable {
    public let destinationStationId: String
    public let vehicleKind: VehicleKind
}

public struct TrafficDriveInputPayload: Codable, Sendable {
    public let throttle: Double  // [-1.0, 1.0]
    public let autoMode: Bool    // 手动输入时强制为 false（驾驶优先）
    public let vehicleKind: VehicleKind
}

public struct TrafficArrivedPayload: Codable, Sendable {
    public let stationId: String
    public let vehicleKind: VehicleKind
    public let alignErrorMeters: Double
    public let openDoorCount: Int
}
