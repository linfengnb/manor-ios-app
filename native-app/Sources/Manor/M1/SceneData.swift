import Foundation

// MARK: - 场景数据解码与校验（契约 §1 + §7.1 + §8.2）
//
// 降级原则（§8.1）：单节点/单字段错误不崩溃、不拖垮整场景。
// - 未知 nodes[].type：跳过该节点并报警告
// - 坐标越界：拒绝该节点，错误码 POSITION_OUT_OF_RANGE（warn）
// - 重复 nodes[].id / teleportPoints[].id：整文件拒绝，NODE_ID_DUPLICATE（error）
// - sceneId 格式错：拒绝加载该场景，SCENE_ID_INVALID（error）
// - scale 分量 ≤0：拒绝该节点；rotationY 超范围归一化；intensity 钳制；颜色格式错用缺省色
// 所有校验问题汇总进 ValidationReport，调用方据此写结构化日志。

/// 校验问题级别（契约 §8.1 三级）
enum ValidationLevel: String, Sendable {
    case fatal, error, warn
}

struct ValidationIssue: Sendable {
    let level: ValidationLevel
    let code: String
    let message: String
    let relatedId: String?
}

struct ValidationReport: Sendable {
    var issues: [ValidationIssue] = []
    var hasFatal: Bool { issues.contains { $0.level == .fatal } }
    var hasError: Bool { issues.contains { $0.level == .error } }
    mutating func add(_ level: ValidationLevel, _ code: String, _ message: String, id: String? = nil) {
        issues.append(ValidationIssue(level: level, code: code, message: message, relatedId: id))
    }
}

enum SceneDataError: LocalizedError {
    case sceneIdInvalid(String)
    case duplicateId(String)
    case decodeFailed(String)
    case fileNotFound(String)

    var errorDescription: String? {
        switch self {
        case .sceneIdInvalid(let v): return "SCENE_ID_INVALID: sceneId 格式错误（\(v)）"
        case .duplicateId(let v): return "NODE_ID_DUPLICATE: id 重复（\(v)）"
        case .decodeFailed(let v): return "场景 JSON 解码失败：\(v)"
        case .fileNotFound(let v): return "场景文件不存在：\(v)"
        }
    }

    var code: String {
        switch self {
        case .sceneIdInvalid: return "SCENE_ID_INVALID"
        case .duplicateId: return "NODE_ID_DUPLICATE"
        case .decodeFailed: return "SCENE_DECODE_FAILED"
        case .fileNotFound: return "RESOURCE_MISSING"
        }
    }
}

// MARK: - 契约 §1 数据结构

struct Vec3: Codable, Equatable, Sendable {
    var x: Float
    var y: Float
    var z: Float

    init(_ x: Float, _ y: Float, _ z: Float) { self.x = x; self.y = y; self.z = z }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        guard container.count == 3 else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Vec3 需要恰好 3 个分量")
        }
        self.x = try container.decode(Float.self)
        self.y = try container.decode(Float.self)
        self.z = try container.decode(Float.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(x)
        try container.encode(y)
        try container.encode(z)
    }

    var simd: SIMD3<Float> { SIMD3<Float>(x, y, z) }
    static let zero = Vec3(0, 0, 0)
    static let one = Vec3(1, 1, 1)
}

struct NodeTransform: Codable, Sendable {
    var position: Vec3
    var rotationY: Float
    var scale: Vec3

    enum CodingKeys: String, CodingKey { case position, rotationY, scale }

    init(position: Vec3, rotationY: Float = 0, scale: Vec3 = .one) {
        self.position = position
        self.rotationY = rotationY
        self.scale = scale
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.position = try c.decode(Vec3.self, forKey: .position)
        self.rotationY = try c.decodeIfPresent(Float.self, forKey: .rotationY) ?? 0
        self.scale = try c.decodeIfPresent(Vec3.self, forKey: .scale) ?? .one
    }
}

struct ColliderData: Codable, Sendable {
    var kind: String
    var size: Vec3?
    var isTrigger: Bool

    enum CodingKeys: String, CodingKey { case kind, size, isTrigger }

    init(kind: String = "none", size: Vec3? = nil, isTrigger: Bool = false) {
        self.kind = kind
        self.size = size
        self.isTrigger = isTrigger
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "none"
        self.size = try c.decodeIfPresent(Vec3.self, forKey: .size)
        self.isTrigger = try c.decodeIfPresent(Bool.self, forKey: .isTrigger) ?? false
    }

    var isValidKind: Bool { ["box", "capsule", "mesh", "none"].contains(kind) }
}

struct LodData: Codable, Sendable {
    var near: String?
    var far: String?
    var switchDistance: Float

    enum CodingKeys: String, CodingKey { case near, far, switchDistance }

    init(near: String? = nil, far: String? = nil, switchDistance: Float = 25) {
        self.near = near
        self.far = far
        self.switchDistance = switchDistance
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.near = try c.decodeIfPresent(String.self, forKey: .near)
        self.far = try c.decodeIfPresent(String.self, forKey: .far)
        let raw = try c.decodeIfPresent(Float.self, forKey: .switchDistance) ?? 25
        self.switchDistance = raw > 0 ? min(raw, 200) : 25
    }
}

/// 节点类型（契约 §1：mesh/sprite/group/water/rail/elevator/door）
enum NodeType: String, Sendable {
    case mesh, sprite, group, water, rail, elevator, door
}

struct SceneNodeData: Codable, Sendable {
    var id: String
    var type: String
    var mesh: String?
    var material: String?
    var transform: NodeTransform
    var collider: ColliderData?
    var lod: LodData?
    var tags: [String]

    enum CodingKeys: String, CodingKey {
        case id, type, mesh, material, transform, collider, lod, tags
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.type = try c.decode(String.self, forKey: .type)
        self.mesh = try c.decodeIfPresent(String.self, forKey: .mesh)
        self.material = try c.decodeIfPresent(String.self, forKey: .material)
        self.transform = try c.decode(NodeTransform.self, forKey: .transform)
        self.collider = try c.decodeIfPresent(ColliderData.self, forKey: .collider)
        self.lod = try c.decodeIfPresent(LodData.self, forKey: .lod)
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    }

    var nodeType: NodeType? { NodeType(rawValue: type) }
}

struct DoorData: Codable, Sendable {
    var id: String
    var nodeId: String
    var openMode: String
    var colliderWhenClosed: Bool

    enum CodingKeys: String, CodingKey { case id, nodeId, openMode, colliderWhenClosed }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.nodeId = try c.decode(String.self, forKey: .nodeId)
        let raw = try c.decode(String.self, forKey: .openMode)
        self.openMode = ["auto", "manual", "locked"].contains(raw) ? raw : "manual"
        self.colliderWhenClosed = try c.decode(Bool.self, forKey: .colliderWhenClosed)
    }
}

struct TeleportPointData: Codable, Sendable {
    var id: String
    var name: String
    var position: Vec3
    var yaw: Float
    var floor: String

    enum CodingKeys: String, CodingKey { case id, name, position, yaw, floor }

    init(id: String, name: String, position: Vec3, yaw: Float = 0, floor: String) {
        self.id = id; self.name = name; self.position = position; self.yaw = yaw; self.floor = floor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.position = try c.decode(Vec3.self, forKey: .position)
        self.yaw = try c.decodeIfPresent(Float.self, forKey: .yaw) ?? 0
        self.floor = try c.decode(String.self, forKey: .floor)
    }

    var manorFloor: ManorFloor? { ManorFloor(rawValue: floor) }
}

struct LightData: Codable, Sendable {
    var id: String
    var kind: String
    var position: Vec3
    var intensity: Float
    var color: String

    enum CodingKeys: String, CodingKey { case id, kind, position, intensity, color }

    init(id: String, kind: String, position: Vec3, intensity: Float, color: String) {
        self.id = id
        self.kind = kind
        self.position = position
        self.intensity = min(max(intensity, 0), 10)
        self.color = LightData.isValidHexColor(color) ? color : "#ffffff"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.kind = try c.decode(String.self, forKey: .kind)
        self.position = try c.decode(Vec3.self, forKey: .position)
        let rawIntensity = try c.decodeIfPresent(Float.self, forKey: .intensity) ?? 1.0
        self.intensity = min(max(rawIntensity, 0), 10)
        let rawColor = try c.decodeIfPresent(String.self, forKey: .color) ?? "#ffffff"
        self.color = LightData.isValidHexColor(rawColor) ? rawColor : "#ffffff"
    }

    static func isValidHexColor(_ s: String) -> Bool {
        guard s.count == 7, s.hasPrefix("#") else { return false }
        return s.dropFirst().allSatisfy { $0.isHexDigit }
    }

    var isValidKind: Bool { ["point", "directional", "spot", "ambient"].contains(kind) }
}

struct SceneFile: Codable, Sendable {
    var sceneId: String
    var version: Int
    var nodes: [SceneNodeData]
    var doors: [DoorData]
    var teleportPoints: [TeleportPointData]
    var lights: [LightData]

    enum CodingKeys: String, CodingKey {
        case sceneId, version, nodes, doors, teleportPoints, lights
    }

    init(sceneId: String, version: Int, nodes: [SceneNodeData], doors: [DoorData],
         teleportPoints: [TeleportPointData], lights: [LightData]) {
        self.sceneId = sceneId
        self.version = version
        self.nodes = nodes
        self.doors = doors
        self.teleportPoints = teleportPoints
        self.lights = lights
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sceneId = try c.decode(String.self, forKey: .sceneId)
        self.version = try c.decode(Int.self, forKey: .version)
        self.nodes = try c.decodeIfPresent([SceneNodeData].self, forKey: .nodes) ?? []
        self.doors = try c.decodeIfPresent([DoorData].self, forKey: .doors) ?? []
        self.teleportPoints = try c.decodeIfPresent([TeleportPointData].self, forKey: .teleportPoints) ?? []
        self.lights = try c.decodeIfPresent([LightData].self, forKey: .lights) ?? []
    }

    static func empty(sceneId: String) -> SceneFile {
        SceneFile(sceneId: sceneId, version: 1, nodes: [], doors: [],
                  teleportPoints: [TeleportPointData(id: "tp-\(sceneId)", name: "出生点",
                                                     position: Vec3(0, 0, 5), yaw: 0, floor: "F1")],
                  lights: [LightData(id: "\(sceneId)-light-ambient", kind: "ambient",
                                     position: Vec3(0, 5, 0), intensity: 1.0, color: "#ffffff")])
    }
}

extension LightData {
    init(id: String, kind: String, position: Vec3, intensity: Float, color: String) {
        self.id = id; self.kind = kind; self.position = position
        self.intensity = intensity; self.color = color
    }
}

// MARK: - 加载与校验

enum SceneData {
    /// 坐标范围（契约卷首 + §7.1）
    static let xRange: ClosedRange<Float> = -80...80
    static let yRange: ClosedRange<Float> = -9...20
    static let zRange: ClosedRange<Float> = -60...60

    static func load(from url: URL) throws -> SceneFile {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SceneDataError.fileNotFound(url.lastPathComponent)
        }
        let data = try Data(contentsOf: url)
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> SceneFile {
        let decoder = JSONDecoder()
        let raw: SceneFile
        do {
            raw = try decoder.decode(SceneFile.self, from: data)
        } catch {
            throw SceneDataError.decodeFailed(String(describing: error).prefix(200).description)
        }
        let (scene, report) = validate(raw)
        if let fatal = report.issues.first(where: { $0.code == "SCENE_ID_INVALID" }) {
            throw SceneDataError.sceneIdInvalid(fatal.relatedId ?? raw.sceneId)
        }
        if let dup = report.issues.first(where: { $0.code == "NODE_ID_DUPLICATE" }) {
            throw SceneDataError.duplicateId(dup.relatedId ?? "")
        }
        // 其余 warn/error 已降级处理在 scene 中，调用方可通过 validateDetailed 取报告
        _ = report
        return scene
    }

    /// 完整校验：返回降级后的场景与报告（供日志与自检页使用）
    static func validateDetailed(_ data: Data) throws -> (scene: SceneFile, report: ValidationReport) {
        let decoder = JSONDecoder()
        let raw = try decoder.decode(SceneFile.self, from: data)
        return validate(raw)
    }

    static func validate(_ raw: SceneFile) -> (scene: SceneFile, report: ValidationReport) {
        var report = ValidationReport()
        var scene = raw

        // sceneId：^[a-z0-9][a-z0-9-]{0,63}$
        if !isValidSceneId(scene.sceneId) {
            report.add(.error, "SCENE_ID_INVALID", "sceneId 格式错误，拒绝加载该场景", id: scene.sceneId)
            return (scene, report)
        }
        if scene.version < 1 {
            report.add(.error, "SCENE_ID_INVALID", "version 必须 ≥1，当前 \(scene.version)", id: scene.sceneId)
            scene.version = 1
        }

        // 节点 id 重复：整文件拒绝
        var seenNodeIds = Set<String>()
        for node in scene.nodes {
            if node.id.isEmpty || node.id.count > 80 {
                report.add(.error, "NODE_ID_DUPLICATE", "节点 id 为空或超长（≤80）", id: node.id)
            }
            if seenNodeIds.contains(node.id) {
                report.add(.error, "NODE_ID_DUPLICATE", "节点 id 重复，整文件拒绝", id: node.id)
            }
            seenNodeIds.insert(node.id)
        }

        // 传送点 id 重复：整文件拒绝；须 tp- 前缀
        var seenTpIds = Set<String>()
        for tp in scene.teleportPoints {
            if seenTpIds.contains(tp.id) {
                report.add(.error, "NODE_ID_DUPLICATE", "传送点 id 重复，整文件拒绝", id: tp.id)
            }
            seenTpIds.insert(tp.id)
            if !tp.id.hasPrefix("tp-") {
                report.add(.warn, "POSITION_OUT_OF_RANGE", "传送点 id 建议 tp- 前缀", id: tp.id)
            }
        }

        // 逐节点降级校验
        var keptNodes: [SceneNodeData] = []
        keptNodes.reserveCapacity(scene.nodes.count)
        for var node in scene.nodes {
            // 未知 type：跳过
            guard node.nodeType != nil else {
                report.add(.warn, "RESOURCE_MISSING", "未知节点 type「\(node.type)」已跳过", id: node.id)
                continue
            }
            // 坐标越界：拒绝节点
            let p = node.transform.position
            if !xRange.contains(p.x) || !yRange.contains(p.y) || !zRange.contains(p.z) {
                report.add(.warn, "POSITION_OUT_OF_RANGE",
                           "坐标越界 x∈[-80,80] y∈[-9,20] z∈[-60,60]，已拒绝该节点", id: node.id)
                continue
            }
            // scale ≤0：拒绝；>100 钳制
            let s = node.transform.scale
            if s.x <= 0 || s.y <= 0 || s.z <= 0 {
                report.add(.warn, "POSITION_OUT_OF_RANGE", "scale 分量必须 >0，已拒绝该节点", id: node.id)
                continue
            }
            if s.x > 100 || s.y > 100 || s.z > 100 {
                node.transform.scale = Vec3(min(s.x, 100), min(s.y, 100), min(s.z, 100))
                report.add(.warn, "POSITION_OUT_OF_RANGE", "scale 超过 100 已钳制", id: node.id)
            }
            // rotationY 归一化到 [-π, π]
            node.transform.rotationY = normalizeAngle(node.transform.rotationY)
            // mesh 类必填 mesh 资源 id
            if node.nodeType == .mesh {
                if let mesh = node.mesh {
                    if !ResourceID.isValid(mesh, category: "mesh") {
                        report.add(.warn, "RESOURCE_MISSING", "mesh 资源 id 不合规：\(mesh)", id: node.id)
                    }
                } else {
                    report.add(.warn, "RESOURCE_MISSING", "mesh 节点缺少 mesh 字段，将用占位几何", id: node.id)
                }
            }
            if let mat = node.material, !ResourceID.isValid(mat, category: "mat") {
                report.add(.warn, "RESOURCE_MISSING", "material 资源 id 不合规：\(mat)，将用默认材质", id: node.id)
                node.material = nil
            }
            // collider 未知 kind 按 none；box 尺寸校验
            if var col = node.collider {
                if !col.isValidKind {
                    report.add(.warn, "RESOURCE_MISSING", "未知 collider.kind「\(col.kind)」按 none 处理", id: node.id)
                    col.kind = "none"
                }
                if col.kind == "box" {
                    if let size = col.size {
                        if size.x <= 0 || size.y <= 0 || size.z <= 0 {
                            report.add(.warn, "POSITION_OUT_OF_RANGE", "collider.size 分量必须 >0", id: node.id)
                            col.kind = "none"
                        }
                    } else {
                        report.add(.warn, "RESOURCE_MISSING", "box 碰撞缺少 size，按 none 处理", id: node.id)
                        col.kind = "none"
                    }
                }
                node.collider = col
            }
            keptNodes.append(node)
        }
        scene.nodes = keptNodes

        // 门校验：nodeId 必须指向存在的 door 节点；假门检查
        let doorNodeIds = Set(scene.nodes.filter { $0.nodeType == .door }.map(\.id))
        for door in scene.doors {
            if !doorNodeIds.contains(door.nodeId) {
                report.add(.warn, "RESOURCE_MISSING", "门 nodeId 指向不存在的 door 节点", id: door.id)
            }
            if !door.colliderWhenClosed && door.openMode != "locked" {
                report.add(.warn, "RESOURCE_MISSING", "普通门 colliderWhenClosed=false 为假门，校验报错", id: door.id)
            }
        }

        // 传送点楼层一致性
        for tp in scene.teleportPoints {
            if let declared = tp.manorFloor, declared != .out {
                let inferred = ManorFloor.inferred(fromY: tp.position.y)
                if declared != inferred {
                    report.add(.warn, "POSITION_OUT_OF_RANGE",
                               "传送点 floor 与 position.y 推算不一致，以 position 为准", id: tp.id)
                }
            } else if tp.manorFloor == nil {
                report.add(.warn, "POSITION_OUT_OF_RANGE", "传送点 floor 非法：\(tp.floor)", id: tp.id)
            }
        }

        // 灯光：未知 kind 跳过
        scene.lights = scene.lights.filter { light in
            if !light.isValidKind {
                report.add(.warn, "RESOURCE_MISSING", "未知灯光 kind「\(light.kind)」已跳过", id: light.id)
                return false
            }
            return true
        }

        return (scene, report)
    }

    static func isValidSceneId(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 64 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        guard let first = s.first, first.isLetter || first.isNumber else { return false }
        return true
    }

    static func normalizeAngle(_ a: Float) -> Float {
        guard a.isFinite else { return 0 }
        var v = a
        let twoPi = Float.pi * 2
        while v > Float.pi { v -= twoPi }
        while v < -Float.pi { v += twoPi }
        return v
    }
}

/// 资源 id 解析（契约 §4：res://类别/名称）
enum ResourceID {
    static let categories = ["mesh", "mat", "tex", "audio", "video", "anim"]

    static func parse(_ id: String) -> (category: String, name: String)? {
        guard id.hasPrefix("res://") else { return nil }
        let rest = String(id.dropFirst("res://".count))
        let parts = rest.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, categories.contains(parts[0]) else { return nil }
        let name = parts[1]
        guard !name.isEmpty,
              name.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "-" }),
              !name.hasPrefix("-"), !name.hasSuffix("-") else { return nil }
        return (parts[0], name)
    }

    static func isValid(_ id: String, category: String? = nil) -> Bool {
        guard let parsed = parse(id) else { return false }
        if let category { return parsed.category == category }
        return true
    }

    /// 本地相对路径：mesh/carpet-rect → mesh/carpet-rect（扩展名由 ResourceStore 按类别补）
    static func relativePath(_ id: String) -> String? {
        guard let p = parse(id) else { return nil }
        return "\(p.category)/\(p.name)"
    }
}
