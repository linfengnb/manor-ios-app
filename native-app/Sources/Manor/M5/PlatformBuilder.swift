// M5 交通系统 — 真实站台数据驱动骨架（依据契约 v0.5 + station-data.json）
// 对应规格 M5-OUT-03：站台面 / 两侧双梯 / 双楼梯 / 栏杆正边数据驱动构建接口

import Foundation

public struct PlatformGeometrySpec: Codable, Sendable, Equatable {
    public let platformId: String
    public let name: String
    public let platformCentreXZ: [Double]
    public let platformY: Double
    public let platformLengthM: Double
    public let platformDepthM: Double
    public let platformCentreS: Double
    public let stopSHeadCarCentre: Double
    public let elevatorShaftsXZ: [[Double]]
    public let stairTangentOffsetsM: [Double]
    public let coveredCarsWhenStopped: [Int]
    public let uncoveredCarsDoorsStayShut: [Int]

    public var isTwoSideElevatorsValid: Bool {
        elevatorShaftsXZ.count == 2
    }

    public var isTwoSideStairsValid: Bool {
        stairTangentOffsetsM.count == 2
    }
}

/// 站台构建器骨架（3D Mesh 实例化待 M1/RealityKit CI 联调实测）
public struct PlatformBuilder {
    public static func validatePlatformSpecs(_ specs: [PlatformGeometrySpec]) -> [String] {
        var errors: [String] = []
        for sp in specs {
            if !sp.isTwoSideElevatorsValid {
                errors.append("\(sp.platformId): 电梯数量必须为 2（两侧两梯，0 中间梯）")
            }
            if !sp.isTwoSideStairsValid {
                errors.append("\(sp.platformId): 楼梯数量必须为 2")
            }
            let expectedStopS = sp.platformCentreS + (sp.platformLengthM * 0.5 - 3.8)
            if abs(expectedStopS - sp.stopSHeadCarCentre) > 0.05 {
                errors.append("\(sp.platformId): stopS 与公式不一致")
            }
        }
        return errors
    }
}
