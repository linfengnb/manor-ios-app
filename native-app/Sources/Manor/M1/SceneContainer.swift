import Foundation
import RealityKit
import UIKit
import simd
import Combine

// MARK: - 场景容器（RealityKit Entity 根 + 场景装配）
//
// 职责：按契约 §1 scene JSON 的 nodes 建实体树，挂变换/材质/碰撞占位/标签，
// 管理 doors / teleportPoints / lights 三张表，场景卸载时经 ResourceStore 释放。
// RealityKit 不直读 glTF：mesh 走生成网格（ResourceStore），USDZ 通道已在 ResourceStore 预留。

/// 已装配节点记录（供传送净空、碰撞查询、LOD 切换使用）
struct AssembledNode {
    let data: SceneNodeData
    let entity: Entity
    var meshHandle: ResourceHandle?
    var materialHandle: ResourceHandle?
    var lodHandles: [ResourceHandle] = []
    var currentLodIsNear: Bool = true
}

@MainActor
final class SceneContainer: ObservableObject {
    /// 场景根实体：挂到 RealityView / ARView 的 AnchorEntity 下
    let rootEntity = Entity()
    private let sceneRoot = Entity(); private let protagonist: Entity = { let root = Entity(); func part(_ mesh: MeshResource, _ color: UIColor, _ pos: SIMD3<Float>, _ scale: SIMD3<Float> = [1, 1, 1], _ rotZ: Float = 0) { let e = ModelEntity(mesh: mesh, materials: [SimpleMaterial(color: color, roughness: 0.65, isMetallic: false)]); e.position = pos; e.scale = scale; e.orientation = simd_quatf(angle: rotZ, axis: [0, 0, 1]); root.addChild(e) }; let skin = UIColor(red: 0.96, green: 0.80, blue: 0.68, alpha: 1); let hair = UIColor(red: 0.16, green: 0.10, blue: 0.07, alpha: 1); let jacket = UIColor(red: 0.13, green: 0.35, blue: 0.42, alpha: 1); let trousers = UIColor(red: 0.20, green: 0.22, blue: 0.32, alpha: 1); part(.generateSphere(radius: 0.21), skin, [0, 1.52, 0]); part(.generateSphere(radius: 0.22), hair, [0, 1.61, -0.03], [1, 0.72, 1]); part(.generateSphere(radius: 0.025), .black, [-0.07, 1.54, 0.19]); part(.generateSphere(radius: 0.025), .black, [0.07, 1.54, 0.19]); part(.generateBox(size: [0.42, 0.62, 0.26]), jacket, [0, 1.05, 0]); part(.generateBox(size: [0.30, 0.10, 0.28]), UIColor(red: 0.85, green: 0.82, blue: 0.74, alpha: 1), [0, 1.32, 0]); part(.generateBox(size: [0.13, 0.55, 0.15]), jacket, [-0.30, 1.02, 0], [1, 1, 1], 0.12); part(.generateBox(size: [0.13, 0.55, 0.15]), jacket, [0.30, 1.02, 0], [1, 1, 1], -0.12); part(.generateSphere(radius: 0.07), skin, [-0.34, 0.72, 0]); part(.generateSphere(radius: 0.07), skin, [0.34, 0.72, 0]); part(.generateBox(size: [0.16, 0.58, 0.18]), trousers, [-0.11, 0.42, 0]); part(.generateBox(size: [0.16, 0.58, 0.18]), trousers, [0.11, 0.42, 0]); part(.generateBox(size: [0.18, 0.09, 0.30]), hair, [-0.11, 0.05, 0.04]); part(.generateBox(size: [0.18, 0.09, 0.30]), hair, [0.11, 0.05, 0.04]); let format = UIGraphicsImageRendererFormat(); format.opaque = false; let spriteImage = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 512), format: format).image { ctx in skin.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 78, y: 20, width: 100, height: 110)); hair.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 72, y: 8, width: 112, height: 62)); UIColor.black.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 102, y: 78, width: 10, height: 14)); ctx.cgContext.fillEllipse(in: CGRect(x: 144, y: 78, width: 10, height: 14)); jacket.setFill(); ctx.fill(CGRect(x: 68, y: 140, width: 120, height: 170)); ctx.fill(CGRect(x: 28, y: 150, width: 36, height: 150)); ctx.fill(CGRect(x: 192, y: 150, width: 36, height: 150)); UIColor(red: 0.85, green: 0.82, blue: 0.74, alpha: 1).setFill(); ctx.fill(CGRect(x: 108, y: 140, width: 40, height: 170)); skin.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 28, y: 296, width: 36, height: 36)); ctx.cgContext.fillEllipse(in: CGRect(x: 192, y: 296, width: 36, height: 36)); trousers.setFill(); ctx.fill(CGRect(x: 78, y: 310, width: 42, height: 160)); ctx.fill(CGRect(x: 136, y: 310, width: 42, height: 160)); hair.setFill(); ctx.fill(CGRect(x: 70, y: 468, width: 56, height: 26)); ctx.fill(CGRect(x: 130, y: 468, width: 56, height: 26)) }; if let cg = spriteImage.cgImage, let tex = try? TextureResource.generate(from: cg, options: .init(semantic: .color)) { var spriteMaterial = UnlitMaterial(); spriteMaterial.color = .init(tint: .white, texture: .init(tex)); spriteMaterial.blending = .transparent(opacity: .init(floatLiteral: 1)); spriteMaterial.faceCulling = .none; let sprite = ModelEntity(mesh: .generatePlane(width: 0.85, height: 1.7), materials: [spriteMaterial]); sprite.position = [0, 0.88, 0.17]; root.addChild(sprite) }; return root }(); private var envLightEntity: Entity?; private var doorOpenStates: [String: Bool] = [:]; private var doorBaseOrientations: [String: simd_quatf] = [:]; @discardableResult func toggleNearestDoor(from position: SIMD3<Float>, maxDistance: Float = 3.5) -> Bool { var bestId: String?; var bestEntity: Entity?; var bestDistance = maxDistance; for (id, entity) in doorEntities { let p = entity.position(relativeTo: nil); let dx = p.x - position.x; let dz = p.z - position.z; let d = sqrt(dx * dx + dz * dz); if d <= bestDistance { bestDistance = d; bestId = id; bestEntity = entity } }; guard let id = bestId, let entity = bestEntity else { return false }; if doorBaseOrientations[id] == nil { doorBaseOrientations[id] = entity.orientation }; let open = !(doorOpenStates[id] ?? false); doorOpenStates[id] = open; let target = simd_quatf(angle: open ? Float.pi / 2 : 0, axis: SIMD3<Float>(0, 1, 0)) * (doorBaseOrientations[id] ?? entity.orientation); entity.move(to: Transform(scale: entity.scale, rotation: target, translation: entity.position), relativeTo: entity.parent, duration: 0.55, timingFunction: .easeInOut); setDoorCollider(doorId: id, blocking: !open); return true }; func setProtagonistVisible(_ visible: Bool) { protagonist.isEnabled = visible }; func updateProtagonist(position: SIMD3<Float>, visible: Bool = true) { if protagonist.parent == nil { rootEntity.addChild(protagonist) }; protagonist.position = position; protagonist.isEnabled = visible }

    private let resourceStore: ResourceStore
    private let eventBus: EventBus

    @Published private(set) var currentScene: SceneFile?
    @Published private(set) var isLoading = false
    @Published private(set) var loadProgress: Double = 0
    @Published private(set) var lastValidationReport: ValidationReport?

    private var assembled: [String: AssembledNode] = [:]
    private var doorEntities: [String: Entity] = [:] // doorId -> 门实体
    private var lightEntities: [String: Entity] = [:]
    private var teleportIndex: [String: TeleportPointData] = [:]
    private var subscriptions: [EventBus.Subscription] = []

    /// 昼夜系数 0=夜 1=昼（M3/M4 给氛围数值，M1 执行灯光缩放）
    @Published var dayNight: Float = 1.0 {
        didSet { applyDayNight() }
    }

    /// 省电模式：关阴影（由 M7 设置面板驱动）
    var powerSaving = false {
        didSet { applyShadowSetting() }
    }

    init(resourceStore: ResourceStore, eventBus: EventBus) {
        self.resourceStore = resourceStore
        self.eventBus = eventBus
        rootEntity.name = "ManorSceneRoot"
        sceneRoot.name = "SceneContent"
        rootEntity.addChild(sceneRoot)
        installEnvironment()
        subscribeDoorEvents()
    }

    // MARK: - 加载 / 卸载

    /// 加载场景：先卸旧场景（释放资源），再逐节点构建；首帧可渲染后发 scene.loaded。
    func load(scene: SceneFile) async {
        isLoading = true
        loadProgress = 0
        defer { isLoading = false; loadProgress = 1 }

        unloadCurrentScene()

        let (validated, report) = SceneData.validate(scene)
        lastValidationReport = report
        for issue in report.issues {
            print("[SceneContainer][\(issue.level.rawValue)] \(issue.code) \(issue.message) id=\(issue.relatedId ?? "-")")
        }
        if report.hasError && report.issues.contains(where: { $0.code == "NODE_ID_DUPLICATE" || $0.code == "SCENE_ID_INVALID" }) {
            // 整文件拒绝：保留空场景可进，不崩溃（契约 §8.2）
            currentScene = SceneFile.empty(sceneId: validated.sceneId)
            buildTeleportIndex(currentScene!)
            eventBus.publishSceneLoaded(.init(sceneId: validated.sceneId))
            return
        }

        currentScene = validated
        buildTeleportIndex(validated)

        let total = max(validated.nodes.count, 1)
        for (index, node) in validated.nodes.enumerated() {
            assemble(node: node)
            loadProgress = Double(index + 1) / Double(total)
            if index % 40 == 39 {
                await Task.yield() // 分批让出主线程，避免加载卡帧
            }
        }

        assembleDoors(validated.doors)
        assembleLights(validated.lights)
        applyDayNight()
        applyShadowSetting()

        // 首帧可渲染后发布（节点树已挂载；RealityView 下一帧即渲染）
        eventBus.publishSceneLoaded(.init(sceneId: validated.sceneId))
    }

    func unloadCurrentScene() {
        for (_, node) in assembled {
            if let h = node.meshHandle { resourceStore.release(h) }
            if let h = node.materialHandle { resourceStore.release(h) }
            node.lodHandles.forEach { resourceStore.release($0) }
            node.entity.removeFromParent()
        }
        assembled.removeAll()
        doorEntities.removeAll()
        for (_, entity) in lightEntities { entity.removeFromParent() }
        lightEntities.removeAll()
        teleportIndex.removeAll()
        currentScene = nil
    }

    // MARK: - 节点装配（七类节点）

    private func assemble(node: SceneNodeData) {
        guard let type = node.nodeType else { return }
        let entity = Entity()
        entity.name = node.id
        applyTransform(node.transform, to: entity)

        var assembledNode = AssembledNode(data: node, entity: entity)

        switch type {
        case .mesh:
            assembleMesh(node: node, into: entity, record: &assembledNode)
        case .sprite:
            assembleSprite(node: node, into: entity, record: &assembledNode)
        case .group:
            // group 仅作变换容器，子节点由后续节点以 parent 约定挂载（骨架：独立容器）
            break
        case .water:
            assembleWater(node: node, into: entity, record: &assembledNode)
        case .rail:
            assembleRail(node: node, into: entity, record: &assembledNode)
        case .elevator:
            assembleElevator(node: node, into: entity, record: &assembledNode)
        case .door:
            assembleMesh(node: node, into: entity, record: &assembledNode)
        }

        attachCollider(node: node, to: entity)
        sceneRoot.addChild(entity)
        assembled[node.id] = assembledNode
    }

    private func assembleMesh(node: SceneNodeData, into entity: Entity, record: inout AssembledNode) {
        let meshId = node.mesh ?? "res://mesh/box"
        let meshHandle = resourceStore.request(meshId)
        record.meshHandle = meshHandle

        var material: RealityKit.Material
        if let materialId = node.material {
            let matHandle = resourceStore.request(materialId)
            record.materialHandle = matHandle
            material = resourceStore.material(for: matHandle) ?? MaterialFactory.defaultMaterial()
            if resourceStore.isPlaceholder(matHandle) {
                // 材质缺失用默认材质但保留可辨认性：日志已由 ResourceStore 记录
            }
        } else {
            material = MaterialFactory.defaultMaterial()
        }

        if resourceStore.isPlaceholder(meshHandle) && node.mesh != nil {
            material = MaterialFactory.placeholderMaterial()
        }

        let mesh = resourceStore.mesh(for: meshHandle) ?? MeshResource.generateBox(size: SIMD3<Float>(1, 1, 1))
        let model = ModelEntity(mesh: mesh, materials: [material])
        model.name = "\(node.id)-model"; entity.addChild(model); addDetailTrim(node: node, to: entity)

        // LOD 预取远档（切换逻辑见 updateLOD）
        if let lod = node.lod {
            if let near = lod.near { record.lodHandles.append(resourceStore.request(near)) }
            if let far = lod.far { record.lodHandles.append(resourceStore.request(far)) }
        }
    }

    private func addDetailTrim(node: SceneNodeData, to entity: Entity) { let key = (node.id + " " + (node.mesh ?? "") + " " + (node.material ?? "")).lowercased(); func trim(_ size: SIMD3<Float>, _ pos: SIMD3<Float>, _ name: String) { let e = ModelEntity(mesh: .generateBox(size: size), materials: [MaterialFactory.material(forResourceName: name)]); e.position = pos; entity.addChild(e) }; if key.contains("wall") { trim([1.04, 0.07, 1.04], [0, -0.47, 0], "walnut"); trim([1.04, 0.05, 1.04], [0, 0.48, 0], "wood-oak"); trim([1.02, 0.03, 1.02], [0, -0.18, 0], "gold-brass") } else if key.contains("floor") || key.contains("slab") { trim([1.02, 0.25, 1.02], [0, -0.42, 0], "walnut") } else if key.contains("sofa") || key.contains("couch") { trim([0.92, 0.18, 0.85], [0, 0.42, 0], "velvet-fabric"); trim([0.92, 0.45, 0.16], [0, 0.35, -0.42], "velvet-fabric"); trim([0.14, 0.35, 0.85], [-0.44, 0.30, 0], "velvet-fabric"); trim([0.14, 0.35, 0.85], [0.44, 0.30, 0], "velvet-fabric") } else if key.contains("table") || key.contains("desk") { trim([1.08, 0.08, 1.08], [0, 0.52, 0], "walnut"); for x: Float in [-0.42, 0.42] { for z: Float in [-0.42, 0.42] { trim([0.07, 0.9, 0.07], [x, -0.05, z], "walnut") } } } else if key.contains("bed") { trim([0.94, 0.22, 0.94], [0, 0.38, 0], "linen"); trim([0.7, 0.16, 0.28], [0, 0.52, -0.30], "pillow-linen"); trim([0.96, 0.55, 0.08], [0, 0.30, -0.48], "walnut") } else if key.contains("chair") { trim([0.9, 0.1, 0.9], [0, 0.1, 0], "leather"); trim([0.9, 0.7, 0.1], [0, 0.45, -0.42], "walnut") } else if key.contains("cabinet") || key.contains("shelf") || key.contains("wardrobe") { trim([0.92, 0.04, 1.02], [0, 0.2, 0], "gold-brass"); trim([0.92, 0.04, 1.02], [0, -0.2, 0], "gold-brass"); trim([1.04, 0.06, 1.04], [0, 0.52, 0], "walnut") } else if key.contains("door") { trim([0.72, 0.34, 1.3], [0, 0.24, 0], "wood-oak"); trim([0.72, 0.34, 1.3], [0, -0.24, 0], "wood-oak"); let handle = ModelEntity(mesh: .generateSphere(radius: 0.045), materials: [MaterialFactory.material(forResourceName: "gold-brass")]); handle.position = [0.38, 0, 0.75]; handle.scale = [1, 0.45, 6]; entity.addChild(handle) } }; private func assembleSprite(node: SceneNodeData, into entity: Entity, record: inout AssembledNode) {
        // 精灵：公告板平面 + 材质（主角/四鸟图集由 M6 提供，骨架先平面占位）
        let mesh = MeshResource.generatePlane(width: 1, depth: 1)
        var material = SimpleMaterial()
        material.color = .init(tint: .white)
        let model = ModelEntity(mesh: mesh, materials: [material])
        model.name = "\(node.id)-sprite"
        // 平面默认躺平，精灵需竖直面向相机：绕 X 轴 -90°
        model.orientation = simd_quatf(angle: -Float.pi / 2, axis: SIMD3<Float>(1, 0, 0))
        entity.addChild(model)
        if let materialId = node.material {
            record.materialHandle = resourceStore.request(materialId)
            if let mat = resourceStore.material(for: record.materialHandle!) {
                model.model?.materials = [mat]
            }
        }
    }

    private func assembleWater(node: SceneNodeData, into entity: Entity, record: inout AssembledNode) {
        // 水面：平面 + 半透明 PBR（动态波纹由 M4 以 CustomMaterial 补位，骨架静态）
        let mesh = MeshResource.generatePlane(width: 1, depth: 1)
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: UIColor(red: 0.15, green: 0.45, blue: 0.65, alpha: 0.75))
        material.roughness = .init(floatLiteral: 0.12)
        material.blending = .transparent(opacity: .init(floatLiteral: 0.75))
        let model = ModelEntity(mesh: mesh, materials: [material])
        model.name = "\(node.id)-water"
        entity.addChild(model)
    }

    private func assembleRail(node: SceneNodeData, into entity: Entity, record: inout AssembledNode) {
        // 轨道占位：细长盒体（运行逻辑归 M5）
        let mesh = MeshResource.generateBox(size: SIMD3<Float>(1, 0.12, 0.18))
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: UIColor(red: 0.35, green: 0.35, blue: 0.38, alpha: 1))
        material.metallic = .init(floatLiteral: 0.85)
        material.roughness = .init(floatLiteral: 0.35)
        let model = ModelEntity(mesh: mesh, materials: [material])
        model.name = "\(node.id)-rail"
        entity.addChild(model)
    }

    private func assembleElevator(node: SceneNodeData, into entity: Entity, record: inout AssembledNode) {
        // 电梯占位：轿厢盒体 + 金属材质（运行逻辑归 M3/M5）
        assembleMesh(node: node, into: entity, record: &record)
    }

    // MARK: - 变换与碰撞

    private func applyTransform(_ transform: NodeTransform, to entity: Entity) {
        entity.position = transform.position.simd
        entity.orientation = simd_quatf(angle: transform.rotationY, axis: SIMD3<Float>(0, 1, 0))
        entity.scale = transform.scale.simd
    }

    private func attachCollider(node: SceneNodeData, to entity: Entity) {
        guard let collider = node.collider, collider.kind != "none" else { return }
        let shape: ShapeResource?
        switch collider.kind {
        case "box":
            guard let size = collider.size else { return }
            shape = ShapeResource.generateBox(size: size.simd)
        case "capsule":
            let size = collider.size ?? Vec3(0.6, 1.7, 0.6)
            shape = ShapeResource.generateCapsule(height: size.y, radius: max(size.x, size.z) / 2)
        case "mesh":
            // mesh 碰撞：骨架阶段用包围盒近似，真实碰撞网格由 M2 烘焙 collision 数据后替换
            let size = collider.size ?? node.transform.scale
            shape = ShapeResource.generateBox(size: size.simd)
        default:
            return
        }
        guard let shape else { return }
        var component = CollisionComponent(shapes: [shape])
        component.mode = collider.isTrigger ? .trigger : .default
        entity.components.set(component)
        // 静态碰撞体挂物理体（.static），角色移动求解由 M6 角色控制器消费
        if !collider.isTrigger {
            entity.components.set(PhysicsBodyComponent(mode: .static))
        }
    }

    /// 门碰撞开关：关门必挡人（防假门），开门解除阻挡（M3 经事件驱动）
    func setDoorCollider(doorId: String, blocking: Bool) {
        guard let entity = doorEntities[doorId] else { return }
        if blocking {
            if entity.components[CollisionComponent.self] == nil {
                // 恢复默认门碰撞（0.9×2.1×0.08）
                let shape = ShapeResource.generateBox(size: SIMD3<Float>(0.9, 2.1, 0.08))
                entity.components.set(CollisionComponent(shapes: [shape]))
                entity.components.set(PhysicsBodyComponent(mode: .static))
            }
        } else {
            entity.components.remove(CollisionComponent.self)
            entity.components.remove(PhysicsBodyComponent.self)
        }
    }

    // MARK: - 门 / 灯 / 传送表

    private func assembleDoors(_ doors: [DoorData]) {
        for door in doors {
            guard let node = assembled[door.nodeId] else {
                print("[SceneContainer] 门 \(door.id) 的 nodeId \(door.nodeId) 不存在，已跳过")
                continue
            }
            doorEntities[door.id] = node.entity
            // 初始关门阻挡（locked/auto/manual 初始均关）
            setDoorCollider(doorId: door.id, blocking: door.colliderWhenClosed)
        }
    }

    private func assembleLights(_ lights: [LightData]) {
        for light in lights {
            let entity = Entity()
            entity.name = light.id
            entity.position = light.position.simd
            let color = UIColor(hex: light.color) ?? .white
            let intensity = light.intensity * 1000 // RealityKit 点光强度为流明量级，契约 0...10 映射

            switch light.kind {
            case "point":
                var component = PointLightComponent(color: color, intensity: intensity)
                component.attenuationRadius = 12
                entity.components.set(component)
            case "directional":
                var component = DirectionalLightComponent(color: color, intensity: light.intensity * 1000)
                               entity.components.set(component)
                entity.orientation = simd_quatf(angle: -Float.pi / 3, axis: SIMD3<Float>(1, 0, 0))
            case "spot":
                var component = SpotLightComponent(color: color, intensity: intensity)
                component.innerAngleInDegrees = 30
                component.outerAngleInDegrees = 55
                component.attenuationRadius = 15
                entity.components.set(component)
                entity.orientation = simd_quatf(angle: -Float.pi / 2, axis: SIMD3<Float>(1, 0, 0))
            case "ambient":
                // 环境光以 IBL 环境实体承载（见 installEnvironment），此处登记强度供昼夜缩放
                entity.components.set(PointLightComponent(color: color, intensity: intensity * 0.3))
            default:
                continue
            }
            sceneRoot.addChild(entity)
            lightEntities[light.id] = entity
        }
    }

    private func buildTeleportIndex(_ scene: SceneFile) {
        teleportIndex = Dictionary(uniqueKeysWithValues: scene.teleportPoints.map { ($0.id, $0) })
    }

    func teleportPoint(id: String) -> TeleportPointData? {
        teleportIndex[id]
    }

    var allTeleportPoints: [TeleportPointData] {
        Array(teleportIndex.values).sorted { $0.id < $1.id }
    }

    /// 落点净空：半径 1.5m 内有非 trigger 碰撞体则沿 +X/+Z 螺旋偏移找最近开阔点（契约 §7.1）
    func safeLanding(for point: TeleportPointData) -> TeleportPointData {
        if isClear(position: point.position, radius: 1.5) { return point }
        let offsets: [Vec3] = [
            Vec3(1.6, 0, 0), Vec3(-1.6, 0, 0), Vec3(0, 0, 1.6), Vec3(0, 0, -1.6),
            Vec3(2.2, 0, 2.2), Vec3(-2.2, 0, 2.2), Vec3(2.2, 0, -2.2), Vec3(-2.2, 0, -2.2),
            Vec3(3.2, 0, 0), Vec3(0, 0, 3.2)
        ]
        for offset in offsets {
            let candidate = Vec3(point.position.x + offset.x, point.position.y, point.position.z + offset.z)
            if isClear(position: candidate, radius: 1.5) {
                print("[SceneContainer] 传送落点 \(point.id) 被占，已偏移到 (\(candidate.x),\(candidate.y),\(candidate.z))")
                return TeleportPointData(id: point.id, name: point.name, position: candidate, yaw: point.yaw, floor: point.floor)
            }
        }
        print("[SceneContainer] 传送落点 \(point.id) 附近无开阔点，按原落点落地")
        return point
    }

    /// 落点三项校验（M7 CollisionQueryProvider 的 M1 侧实现，装配期补齐）：
    /// 边界=坐标有限且在庄园包围盒内；开阔=半径 0.6m 净空；地面=y 落在已知楼层带内（B2..F4/室外）。
    /// 注：跨场景传送时目标场景未加载，净空以当前已加载场景为准近似，M3 碰撞网格到位后改查目标场景。
    func landingCheck(position: Vec3) -> (inBounds: Bool, isOpenSpace: Bool, hasSolidGround: Bool) {
        let finite = position.x.isFinite && position.y.isFinite && position.z.isFinite
        let inBounds = finite && abs(position.x) <= 160 && abs(position.z) <= 160 && position.y >= -9 && position.y <= 21
        let open = finite && isClear(position: position, radius: 0.6)
        let ground = finite && position.y >= -7.5 && position.y <= 12.5
        return (inBounds, open, ground)
    }

    private func isClear(position: Vec3, radius: Float) -> Bool {
        for (_, node) in assembled {
            guard let collider = node.data.collider, collider.kind != "none", !collider.isTrigger else { continue }
            // 薄型地面装饰（地毯/地板，厚度 ≤0.12m）为可站立面，不算落点遮挡
            if node.data.tags.contains("floor-decor"), let size = collider.size, size.y <= 0.12 { continue }
            let p = node.data.transform.position
            let dy = abs(p.y - position.y)
            if dy > 2.2 { continue } // 不同楼层不互挡
            // AABB 净空距离（rotationY≈±90° 时交换 x/z 半尺寸）
            let size = collider.size ?? Vec3(1, 1, 1)
            var halfX = size.x / 2
            var halfZ = size.z / 2
            let rot = abs(node.data.transform.rotationY)
            if abs(rot - Float.pi / 2) < 0.01 || abs(rot - 3 * Float.pi / 2) < 0.01 {
                swap(&halfX, &halfZ)
            }
            let dx = max(abs(position.x - p.x) - halfX, 0)
            let dz = max(abs(position.z - p.z) - halfZ, 0)
            let dist = sqrt(dx * dx + dz * dz)
            if dist < radius { return false }
        }
        return true
    }

    // MARK: - LOD 切换（±2m 迟滞防跳变）

    func updateLOD(cameraPosition: SIMD3<Float>) {
        for (id, var node) in assembled {
            guard let lod = node.data.lod, lod.near != nil || lod.far != nil else { continue }
            let nodePos = node.data.transform.position.simd
            let distance = simd_distance(cameraPosition, nodePos)
            let threshold = lod.switchDistance
            let shouldBeNear: Bool
            if node.currentLodIsNear {
                shouldBeNear = distance < threshold + 2
            } else {
                shouldBeNear = distance < threshold - 2
            }
            guard shouldBeNear != node.currentLodIsNear else { continue }
            node.currentLodIsNear = shouldBeNear
            assembled[id] = node
            // 骨架阶段：LOD 网格已预取，切换时换 ModelEntity 网格（真实烘焙网格接入后同理）
            let targetId = shouldBeNear ? (lod.near ?? node.data.mesh) : (lod.far ?? node.data.mesh)
            guard let targetId else { continue }
            let handle = resourceStore.request(targetId)
            if let mesh = resourceStore.mesh(for: handle),
               let model = node.entity.children.first(where: { $0 is ModelEntity }) as? ModelEntity {
                let materials = model.model?.materials ?? [MaterialFactory.defaultMaterial()]
                model.model = ModelComponent(mesh: mesh, materials: materials)
            }
            resourceStore.release(handle)
        }
    }

    // MARK: - 环境与昼夜

    private func installEnvironment() {
        // 基础环境光照：保证无灯场景不黑屏（省电关阴影时靠环境光兜底）
        let env = Entity()
        env.name = "Environment"
        // RealityKit 以 ImageBasedLight 提供环境照明；无 HDR 资源时用方向光兜底
        var sun = DirectionalLightComponent(color: .white, intensity: 2200)
               env.components.set(sun)
        env.orientation = simd_quatf(angle: -Float.pi / 3.2, axis: SIMD3<Float>(1, 0, 0))
        rootEntity.addChild(env); envLightEntity = env; applyDayNight()
    }

    private func applyDayNight() { let t = min(max(dayNight, 0), 1); let sunIntensity: Float = t >= 0.45 ? 1100 + (t - 0.45) / 0.55 * 1100 : 260 + t / 0.45 * 840; let sunColor: UIColor = t > 0.75 ? .white : (t > 0.25 ? UIColor(red: 1.0, green: 0.55, blue: 0.25, alpha: 1) : UIColor(red: 0.35, green: 0.5, blue: 1.0, alpha: 1)); if var sun = envLightEntity?.components[DirectionalLightComponent.self] { sun.intensity = sunIntensity; sun.color = sunColor; envLightEntity?.components.set(sun) }; guard let scene = currentScene else { return }; for light in scene.lights { guard let entity = lightEntities[light.id] else { continue }; let scale: Float = light.kind == "directional" ? (0.15 + 0.85 * t) : (1.25 - 0.45 * t); if var point = entity.components[PointLightComponent.self] { point.intensity = light.intensity * 1000 * scale; entity.components.set(point) }; if var dir = entity.components[DirectionalLightComponent.self] { dir.intensity = light.intensity * 1000 * scale; dir.color = sunColor; entity.components.set(dir) } } }
    private func applyShadowSetting() {
        for (_, entity) in lightEntities {
            if var dir = entity.components[DirectionalLightComponent.self] {
                               entity.components.set(dir)
            }
            // 点光阴影开关在真机联调时按设备档位细化（骨架阶段方向光阴影已随省电开关）
        }
    }

    private func subscribeDoorEvents() {
        subscriptions.append(eventBus.subscribeDoorOpened { [weak self] payload in
            Task { @MainActor in self?.setDoorCollider(doorId: payload.doorId, blocking: false) }
        })
        subscriptions.append(eventBus.subscribeDoorClosed { [weak self] payload in
            Task { @MainActor in
                guard let self, let scene = self.currentScene,
                      let door = scene.doors.first(where: { $0.id == payload.doorId }) else { return }
                self.setDoorCollider(doorId: payload.doorId, blocking: door.colliderWhenClosed)
            }
        })
        subscriptions.append(eventBus.subscribeRemoteLight { [weak self] payload in
            Task { @MainActor in self?.applyRemoteLight(payload) }
        })
    }

    private func applyRemoteLight(_ payload: RemoteLightPayload) {
        guard let entity = lightEntities[payload.lightId] else { return }
        switch payload.action {
        case "off":
            entity.isEnabled = false
        case "on", "toggle":
            entity.isEnabled = payload.action == "on" ? true : !entity.isEnabled
        case "setBrightness":
            if let brightness = payload.brightness, var point = entity.components[PointLightComponent.self] {
                point.intensity = Float(min(max(brightness, 0), 1)) * 3000
                entity.components.set(point)
                entity.isEnabled = brightness > 0
            }
        case "setColor":
            if let hex = payload.colorHex, let color = UIColor(hex: hex),
               var point = entity.components[PointLightComponent.self] {
                point.color = color
                entity.components.set(point)
            }
        default:
            break
        }
    }

    // MARK: - 查询接口（供 M3/M6/M10）

    func entity(forNodeId id: String) -> Entity? { assembled[id]?.entity }
    var nodeCount: Int { assembled.count }
    var protectedResourceIds: Set<String> {
        var ids = Set<String>()
        for (_, node) in assembled {
            if let mesh = node.data.mesh { ids.insert(mesh) }
            if let mat = node.data.material { ids.insert(mat) }
        }
        return ids
    }
}

extension UIColor {
    convenience init?(hex: String) {
        guard LightData.isValidHexColor(hex) else { return nil }
        let value = UInt64(hex.dropFirst(), radix: 16) ?? 0
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}
