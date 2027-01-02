import Foundation
import RealityKit
import UIKit
import Combine

// MARK: - 资源句柄 API（契约 §4）
//
// request(id) -> Handle / release(handle) / prefetch(ids) / residentBytes()
// 同一 id 多处引用共享同一份 GPU 资源，引用计数归零才释放。
// RealityKit 不直读 glTF：mesh 走「生成网格」通道（骨架阶段按资源名生成占位网格），
// USDZ 通道接口已预留（loadUSDZ），后续 M2/M10 接入真实烘焙产物时替换生成逻辑即可。

enum ResourceKind: String, Sendable {
    case mesh, mat, tex, audio, video, anim
}

enum ResourceError: LocalizedError {
    case invalidId(String)
    case missing(String)
    case loadFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .invalidId(let id): return "RESOURCE_MISSING: 资源 id 不合规（\(id)）"
        case .missing(let id): return "RESOURCE_MISSING: 资源不存在（\(id)）"
        case .loadFailed(let id, let reason): return "RESOURCE_MISSING: 资源加载失败（\(id)）：\(reason)"
        }
    }
}

/// 资源句柄：引用计数载体。释放后句柄失效，重复 release 记日志不断言崩溃（契约 §8.1）。
final class ResourceHandle: @unchecked Sendable {
    let id: String
    let kind: ResourceKind
    fileprivate(set) var released = false

    init(id: String, kind: ResourceKind) {
        self.id = id
        self.kind = kind
    }
}

/// 已加载资源条目（GPU 资源 + 字节估算）
final class LoadedResource {
    let id: String
    let kind: ResourceKind
    var mesh: MeshResource?
    var material: RealityKit.Material?
    var texture: TextureResource?
    var estimatedBytes: Int
    var refCount: Int = 0
    var lastAccess: Date = Date()
    /// 是否为缺失占位（占位线框/默认材质），便于验收辨认（契约 §7.1）
    var isPlaceholder: Bool = false

    init(id: String, kind: ResourceKind, estimatedBytes: Int) {
        self.id = id
        self.kind = kind
        self.estimatedBytes = estimatedBytes
    }
}

final class ResourceStore: ObservableObject, @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: LoadedResource] = [:]
    private var handles: [ObjectIdentifier: ResourceHandle] = [:]

    /// 本地资源根目录：优先 Application Support/ManorContent（M9 更新目录），回退 Bundle
    private(set) var contentRootURL: URL?

    @Published private(set) var residentBytesPublished: Int = 0

    init() {
        let fm = FileManager.default
        if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let dir = support.appendingPathComponent("ManorContent", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            contentRootURL = dir
        }
    }

    // MARK: - 契约 §4 API

    /// 请求资源：命中缓存则引用计数 +1 共享同一 GPU 资源；未命中则同步生成/加载。
    /// 失败不抛崩溃：返回占位资源句柄并记日志（契约 §8.3 场景加载资源缺失不重试）。
    @discardableResult
    func request(_ id: String) -> ResourceHandle {
        guard let parsed = ResourceID.parse(id), let kind = ResourceKind(rawValue: parsed.category) else {
            log("request 不合规 id：\(id)，返回占位句柄")
            let handle = ResourceHandle(id: id, kind: .mesh)
            lock.lock(); handles[ObjectIdentifier(handle)] = handle; lock.unlock()
            return handle
        }

        lock.lock()
        if let existing = cache[id] {
            existing.refCount += 1
            existing.lastAccess = Date()
            let handle = ResourceHandle(id: id, kind: kind)
            handles[ObjectIdentifier(handle)] = handle
            lock.unlock()
            publishResidentBytes()
            return handle
        }
        lock.unlock()

        let loaded = loadResource(id: id, kind: kind, name: parsed.name)
        lock.lock()
        // 并发下可能已被其他请求填充：优先复用
        if let raced = cache[id] {
            raced.refCount += 1
            raced.lastAccess = Date()
            let handle = ResourceHandle(id: id, kind: kind)
            handles[ObjectIdentifier(handle)] = handle
            lock.unlock()
            publishResidentBytes()
            return handle
        }
        loaded.refCount = 1
        cache[id] = loaded
        let handle = ResourceHandle(id: id, kind: kind)
        handles[ObjectIdentifier(handle)] = handle
        lock.unlock()
        publishResidentBytes()
        return handle
    }

    /// 释放句柄：引用计数 -1，归零后释放 GPU 资源。
    func release(_ handle: ResourceHandle) {
        lock.lock()
        guard handles[ObjectIdentifier(handle)] != nil, !handle.released else {
            lock.unlock()
            log("重复 release 或未知句柄：\(handle.id)，已忽略")
            return
        }
        handle.released = true
        handles[ObjectIdentifier(handle)] = nil
        if let entry = cache[handle.id] {
            entry.refCount -= 1
            if entry.refCount <= 0 {
                cache[handle.id] = nil
                // GPU 资源随 LoadedResource 析构释放；此处显式断开引用
                entry.mesh = nil
                entry.material = nil
                entry.texture = nil
            }
        }
        lock.unlock()
        publishResidentBytes()
    }

    /// 批量预取：后台生成/加载，不阻塞当前帧；失败不影响当前场景。
    func prefetch(_ ids: [String]) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            for id in ids {
                guard let parsed = ResourceID.parse(id), let kind = ResourceKind(rawValue: parsed.category) else { continue }
                self.lock.lock()
                let exists = self.cache[id] != nil
                self.lock.unlock()
                if exists { continue }
                let loaded = self.loadResource(id: id, kind: kind, name: parsed.name)
                self.lock.lock()
                if self.cache[id] == nil {
                    loaded.refCount = 0 // 预取不占引用，等待 request 认领；LRU 可回收
                    self.cache[id] = loaded
                }
                self.lock.unlock()
            }
            self.publishResidentBytes()
        }
    }

    /// 当前常驻 GPU+纹理字节估算（与 Instruments 对照口径见模块说明）
    func residentBytes() -> Int {
        lock.lock(); defer { lock.unlock() }
        return cache.values.reduce(0) { $0 + $1.estimatedBytes }
    }

    // MARK: - 取用已加载资源（SceneContainer 调用）

    func mesh(for handle: ResourceHandle) -> MeshResource? {
        lock.lock(); defer { lock.unlock() }
        return cache[handle.id]?.mesh
    }

    func material(for handle: ResourceHandle) -> RealityKit.Material? {
        lock.lock(); defer { lock.unlock() }
        return cache[handle.id]?.material
    }

    func isPlaceholder(_ handle: ResourceHandle) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cache[handle.id]?.isPlaceholder ?? true
    }

    func refCount(for id: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return cache[id]?.refCount ?? 0
    }

    /// 内存压力回收：释放引用计数为 0 的预取资源与最久未用资源（M10 策略的引擎侧执行口）
    @discardableResult
    func evictUnreferenced(maxBytesToFree: Int = Int.max) -> Int {
        lock.lock()
        let candidates = cache.values.filter { $0.refCount <= 0 }.sorted { $0.lastAccess < $1.lastAccess }
        var freed = 0
        for entry in candidates {
            if freed >= maxBytesToFree { break }
            freed += entry.estimatedBytes
            entry.mesh = nil; entry.material = nil; entry.texture = nil
            cache[entry.id] = nil
        }
        lock.unlock()
        publishResidentBytes()
        return freed
    }

    /// 按 LRU 释放指定字节数（压力橙/红档用；当前场景资源由调用方保护名单豁免）
    @discardableResult
    func evictLRU(bytesToFree: Int, protectedIds: Set<String>) -> Int {
        lock.lock()
        let candidates = cache.values
            .filter { !protectedIds.contains($0.id) }
            .sorted { $0.lastAccess < $1.lastAccess }
        var freed = 0
        for entry in candidates {
            if freed >= bytesToFree { break }
            freed += entry.estimatedBytes
            entry.mesh = nil; entry.material = nil; entry.texture = nil
            cache[entry.id] = nil
        }
        lock.unlock()
        publishResidentBytes()
        return freed
    }

    // MARK: - 加载实现（生成网格 + USDZ 通道预留）

    private func loadResource(id: String, kind: ResourceKind, name: String) -> LoadedResource {
        switch kind {
        case .mesh:
            return loadMesh(id: id, name: name)
        case .mat:
            return loadMaterial(id: id, name: name)
        case .tex:
            return loadTexture(id: id, name: name)
        case .audio, .video, .anim:
            // 骨架阶段：音频/视频/动画由 M4/M6/M7 子系统消费，此处登记占位字节
            let entry = LoadedResource(id: id, kind: kind, estimatedBytes: 64 * 1024)
            entry.isPlaceholder = true
            return entry
        }
    }

    private func loadMesh(id: String, name: String) -> LoadedResource {
        // 1) USDZ 通道（预留）：内容目录存在 mesh/<name>.usdz 时走 USDZ 加载
        if let url = localURL(relativePath: "mesh/\(name).usdz"), FileManager.default.fileExists(atPath: url.path) {
            if let entry = loadUSDZMesh(id: id, url: url) {
                return entry
            }
        }
        // 2) 生成网格通道：按资源名语义生成（骨架阶段的可编译占位实现，非纯占位符）
        let entry = LoadedResource(id: id, kind: .mesh, estimatedBytes: 0)
        let mesh = GeneratedMeshFactory.mesh(forResourceName: name)
        entry.mesh = mesh
        entry.estimatedBytes = GeneratedMeshFactory.estimatedBytes(forResourceName: name)
        entry.isPlaceholder = GeneratedMeshFactory.isPlaceholderName(name)
        if entry.isPlaceholder {
            log("mesh 资源缺失，使用占位线框：\(id)（RESOURCE_MISSING）")
        }
        return entry
    }

    private func loadUSDZMesh(id: String, url: URL) -> LoadedResource? {
        // RealityKit Entity.load(contentsOf:) 同步加载 USDZ；骨架阶段提取首个 ModelEntity 的网格
        do {
            let entity = try Entity.load(contentsOf: url)
            if let model = findFirstModelEntity(in: entity), let mesh = model.model?.mesh {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 512 * 1024
                let entry = LoadedResource(id: id, kind: .mesh, estimatedBytes: size)
                entry.mesh = mesh
                entry.material = model.model?.materials.first
                entry.isPlaceholder = false
                return entry
            }
            log("USDZ 无可用 ModelEntity，回退生成网格：\(id)")
            return nil
        } catch {
            log("USDZ 加载失败，回退生成网格：\(id) \(error.localizedDescription)")
            return nil
        }
    }

    private func findFirstModelEntity(in entity: Entity) -> ModelEntity? {
        if let model = entity as? ModelEntity { return model }
        for child in entity.children {
            if let found = findFirstModelEntity(in: child) { return found }
        }
        return nil
    }

    private func loadMaterial(id: String, name: String) -> LoadedResource {
        let entry = LoadedResource(id: id, kind: .mat, estimatedBytes: 8 * 1024)
        entry.material = MaterialFactory.material(forResourceName: name)
        entry.isPlaceholder = MaterialFactory.isPlaceholderName(name)
        if entry.isPlaceholder {
            log("材质资源缺失，使用默认材质：\(id)（RESOURCE_MISSING）")
        }
        return entry
    }

    private func loadTexture(id: String, name: String) -> LoadedResource {
        let entry = LoadedResource(id: id, kind: .tex, estimatedBytes: 256 * 1024)
        // 同步命名加载（Bundle/资产目录）；内容目录文件纹理走 M2 烘焙后的异步通道（联调项）
        if let texture = try? TextureResource.load(named: name) {
            entry.texture = texture
            entry.isPlaceholder = false
        } else {
            entry.isPlaceholder = true
            log("纹理资源缺失：\(id)（RESOURCE_MISSING）")
        }
        return entry
    }

    private func localURL(relativePath: String) -> URL? {
        if let root = contentRootURL {
            let url = root.appendingPathComponent(relativePath)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        // Bundle 回退：按文件名查
        let fileName = (relativePath as NSString).lastPathComponent
        let ext = (fileName as NSString).pathExtension
        let base = (fileName as NSString).deletingPathExtension
        return Bundle.main.url(forResource: base, withExtension: ext)
    }

    private func publishResidentBytes() {
        let value = residentBytes()
        DispatchQueue.main.async { [weak self] in
            self?.residentBytesPublished = value
        }
    }

    private func log(_ message: String) {
        print("[ResourceStore] \(message)")
    }
}

// MARK: - 生成网格工厂（骨架阶段：按资源名生成可辨认几何）

enum GeneratedMeshFactory {
    /// 已知资源名 → 生成策略；未知名称返回占位线框盒并标 isPlaceholder
    static func mesh(forResourceName name: String) -> MeshResource {
        let key = name.lowercased()
        if key.contains("carpet") || key.contains("floor") || key.contains("plane") {
            return MeshResource.generatePlane(width: 1, depth: 1)
        }
        if key.contains("sphere") || key.contains("ball") || key.contains("globe") {
            return MeshResource.generateSphere(radius: 0.5)
        }
        if key.contains("cylinder") || key.contains("column") || key.contains("pillar") || key.contains("pole") {
            return MeshResource.generateBox(size: [1, 1, 1])
        }
        if key.contains("cone") {
            return MeshResource.generateBox(size: [1, 1, 1])
        }
        if key.contains("door") {
            return MeshResource.generateBox(size: [1, 1, 1])
        }
        if key.contains("wall") {
            return MeshResource.generateBox(size: SIMD3<Float>(1, 1, 0.12))
        }
        if key.contains("stair") || key.contains("step") {
            return MeshResource.generateBox(size: SIMD3<Float>(1, 0.18, 0.3))
        }
        if key.contains("table") || key.contains("desk") {
            return MeshResource.generateBox(size: SIMD3<Float>(1.2, 0.75, 0.7))
        }
        if key.contains("sofa") || key.contains("couch") {
            return MeshResource.generateBox(size: SIMD3<Float>(2.2, 0.8, 0.95))
        }
        if key.contains("bed") {
            return MeshResource.generateBox(size: SIMD3<Float>(1.6, 0.55, 2.1))
        }
        if key.contains("water") || key.contains("pool") {
            return MeshResource.generatePlane(width: 1, depth: 1)
        }
        // 默认单位盒：节点 scale 负责实际尺寸（与契约 §1 transform.scale 语义一致）
        return MeshResource.generateBox(size: SIMD3<Float>(1, 1, 1))
    }

    static func estimatedBytes(forResourceName name: String) -> Int {
        let key = name.lowercased()
        if key.contains("sphere") { return 48 * 1024 }
        if key.contains("cylinder") || key.contains("column") { return 32 * 1024 }
        return 12 * 1024
    }

    static func isPlaceholderName(_ name: String) -> Bool {
        let known = ["carpet", "floor", "plane", "sphere", "ball", "globe", "cylinder", "column",
                     "pillar", "pole", "cone", "door", "wall", "stair", "step", "table", "desk",
                     "sofa", "couch", "bed", "water", "pool", "box", "rect", "hi", "lo", "elevator", "cabin", "slab", "rail", "track"]
        let key = name.lowercased()
        return !known.contains { key.contains($0) }
    }
}

// MARK: - 材质工厂（PBR 参数映射）

enum MaterialFactory {
    /// 按材质资源名映射 PBR 参数（骨架阶段：名称语义 → 颜色/粗糙度/金属度）
    /// 后续 M2 烘焙 materials.json 后，此处改为读参数表。
    static var textureCache: [String: TextureResource] = [:]; static func proceduralTexture(key: String, base: UIColor, accent: UIColor) -> TextureResource? { if let cached = textureCache[key] { return cached }; let size = CGSize(width: 256, height: 256); let image = UIGraphicsImageRenderer(size: size).image { ctx in base.setFill(); ctx.fill(CGRect(origin: .zero, size: size)); accent.setStroke(); accent.setFill(); if key.contains("floor") || key.contains("wood") || key.contains("oak") || key.contains("walnut") || key.contains("door") { for i in 0..<8 { let y = CGFloat(i) * 32; ctx.cgContext.setLineWidth(2); ctx.cgContext.move(to: CGPoint(x: 0, y: y)); ctx.cgContext.addLine(to: CGPoint(x: 256, y: y)); ctx.cgContext.strokePath(); for j in 0..<5 { let gy = y + 6 + CGFloat((i * 7 + j * 11) % 22); ctx.cgContext.setLineWidth(1); ctx.cgContext.move(to: CGPoint(x: 0, y: gy)); ctx.cgContext.addCurve(to: CGPoint(x: 256, y: gy + 3), control1: CGPoint(x: 80, y: gy - 4), control2: CGPoint(x: 170, y: gy + 5)); ctx.cgContext.strokePath() } } } else if key.contains("wall") || key.contains("plaster") { for i in 0..<8 { ctx.fill(CGRect(x: CGFloat(i) * 32, y: 0, width: 3, height: 256)) }; for x in stride(from: 16, through: 240, by: 32) { for y in stride(from: 16, through: 240, by: 32) { ctx.cgContext.fillEllipse(in: CGRect(x: CGFloat(x - 3), y: CGFloat(y - 3), width: 6, height: 6)) } } } else if key.contains("carpet") { for i in 0..<6 { ctx.cgContext.setLineWidth(2); ctx.cgContext.stroke(CGRect(x: CGFloat(10 + i * 18), y: CGFloat(10 + i * 18), width: CGFloat(236 - i * 36), height: CGFloat(236 - i * 36))) } } else if key.contains("marble") || key.contains("stone") { for i in 0..<10 { ctx.cgContext.setLineWidth(1); ctx.cgContext.move(to: CGPoint(x: CGFloat(i * 29 % 256), y: 0)); ctx.cgContext.addCurve(to: CGPoint(x: CGFloat((i * 47 + 60) % 256), y: 256), control1: CGPoint(x: 60, y: 80), control2: CGPoint(x: 190, y: 170)); ctx.cgContext.strokePath() } } else { for i in 0..<500 { ctx.fill(CGRect(x: CGFloat((i * 37) % 256), y: CGFloat((i * 91) % 256), width: 2, height: 2)) } } }; guard let cg = image.cgImage, let tex = try? TextureResource.generate(from: cg, options: .init(semantic: .color)) else { return nil }; textureCache[key] = tex; return tex }; static func material(forResourceName name: String) -> RealityKit.Material { let key = name.lowercased(); var baseColor = UIColor(red: 0.90, green: 0.86, blue: 0.78, alpha: 1); var accent = UIColor(red: 0.72, green: 0.64, blue: 0.50, alpha: 1); var roughness: Float = 0.8; var metallic: Float = 0.0; if key.contains("floor") || key.contains("slab") { baseColor = UIColor(red: 0.58, green: 0.40, blue: 0.24, alpha: 1); accent = UIColor(red: 0.38, green: 0.24, blue: 0.13, alpha: 1); roughness = 0.55 } else if key.contains("carpet") { baseColor = UIColor(red: 0.48, green: 0.07, blue: 0.11, alpha: 1); accent = UIColor(red: 0.80, green: 0.62, blue: 0.30, alpha: 1); roughness = 0.95 } else if key.contains("walnut") || key.contains("door") { baseColor = UIColor(red: 0.36, green: 0.22, blue: 0.12, alpha: 1); accent = UIColor(red: 0.22, green: 0.13, blue: 0.07, alpha: 1); roughness = 0.5 } else if key.contains("wood") || key.contains("oak") || key.contains("table") || key.contains("desk") || key.contains("chair") || key.contains("cabinet") || key.contains("shelf") { baseColor = UIColor(red: 0.55, green: 0.36, blue: 0.20, alpha: 1); accent = UIColor(red: 0.36, green: 0.22, blue: 0.11, alpha: 1); roughness = 0.55 } else if key.contains("marble") { baseColor = UIColor(red: 0.90, green: 0.89, blue: 0.86, alpha: 1); accent = UIColor(red: 0.62, green: 0.64, blue: 0.68, alpha: 1); roughness = 0.22 } else if key.contains("stone") || key.contains("brick") || key.contains("concrete") { baseColor = UIColor(red: 0.62, green: 0.58, blue: 0.52, alpha: 1); accent = UIColor(red: 0.45, green: 0.41, blue: 0.36, alpha: 1); roughness = 0.9 } else if key.contains("gold") || key.contains("brass") { baseColor = UIColor(red: 0.83, green: 0.65, blue: 0.28, alpha: 1); accent = UIColor(red: 0.65, green: 0.48, blue: 0.16, alpha: 1); roughness = 0.28; metallic = 1.0 } else if key.contains("metal") || key.contains("steel") || key.contains("iron") { baseColor = UIColor(red: 0.55, green: 0.58, blue: 0.62, alpha: 1); accent = UIColor(red: 0.38, green: 0.40, blue: 0.44, alpha: 1); roughness = 0.35; metallic = 0.9 } else if key.contains("glass") || key.contains("window") { baseColor = UIColor(red: 0.72, green: 0.85, blue: 0.92, alpha: 0.35); accent = UIColor.white; roughness = 0.08 } else if key.contains("water") || key.contains("pool") { baseColor = UIColor(red: 0.15, green: 0.45, blue: 0.65, alpha: 0.75); accent = UIColor(red: 0.5, green: 0.8, blue: 0.95, alpha: 1); roughness = 0.15 } else if key.contains("wall") || key.contains("plaster") { baseColor = UIColor(red: 0.94, green: 0.90, blue: 0.82, alpha: 1); accent = UIColor(red: 0.84, green: 0.78, blue: 0.66, alpha: 1); roughness = 0.92 } else if key.contains("sofa") || key.contains("velvet") || key.contains("fabric") || key.contains("curtain") { baseColor = UIColor(red: 0.16, green: 0.38, blue: 0.40, alpha: 1); accent = UIColor(red: 0.10, green: 0.26, blue: 0.28, alpha: 1); roughness = 0.95 } else if key.contains("bed") || key.contains("linen") || key.contains("pillow") { baseColor = UIColor(red: 0.92, green: 0.90, blue: 0.86, alpha: 1); accent = UIColor(red: 0.78, green: 0.74, blue: 0.68, alpha: 1); roughness = 0.95 } else if key.contains("leather") { baseColor = UIColor(red: 0.35, green: 0.20, blue: 0.12, alpha: 1); accent = UIColor(red: 0.24, green: 0.13, blue: 0.08, alpha: 1); roughness = 0.55 } else if key.contains("plant") || key.contains("leaf") || key.contains("grass") || key.contains("tree") { baseColor = UIColor(red: 0.22, green: 0.45, blue: 0.22, alpha: 1); accent = UIColor(red: 0.14, green: 0.32, blue: 0.15, alpha: 1); roughness = 0.9 } else if key.contains("ceramic") || key.contains("porcelain") || key.contains("white") { baseColor = UIColor(red: 0.96, green: 0.96, blue: 0.94, alpha: 1); accent = UIColor(red: 0.82, green: 0.82, blue: 0.80, alpha: 1); roughness = 0.3 } else if key.contains("roof") { baseColor = UIColor(red: 0.45, green: 0.25, blue: 0.20, alpha: 1); accent = UIColor(red: 0.32, green: 0.17, blue: 0.14, alpha: 1); roughness = 0.85 } else if key.contains("dark") { baseColor = UIColor(red: 0.16, green: 0.14, blue: 0.16, alpha: 1); accent = UIColor(red: 0.08, green: 0.07, blue: 0.09, alpha: 1); roughness = 0.85 }; var material = PhysicallyBasedMaterial(); if let tex = proceduralTexture(key: key, base: baseColor, accent: accent) { material.baseColor = .init(tint: .white, texture: .init(tex)) } else { material.baseColor = .init(tint: baseColor) }; material.roughness = .init(floatLiteral: roughness); material.metallic = .init(floatLiteral: metallic); if baseColor.cgColor.alpha < 1 { material.blending = .transparent(opacity: .init(floatLiteral: Float(baseColor.cgColor.alpha))) }; return material }

    static func isPlaceholderName(_ name: String) -> Bool {
        let known = ["carpet", "wood", "oak", "marble", "gold", "brass", "glass", "water",
                     "wall", "plaster", "leather", "dark", "white", "default", "floor", "slab", "walnut", "door", "table", "desk", "chair", "cabinet", "shelf", "stone", "brick", "concrete", "metal", "steel", "iron", "window", "pool", "sofa", "velvet", "fabric", "curtain", "bed", "linen", "pillow", "plant", "leaf", "grass", "tree", "ceramic", "porcelain", "roof", "lamp", "book", "rug", "tile", "paint"]
        let key = name.lowercased()
        return !known.contains { key.contains($0) }
    }

    static func defaultMaterial() -> RealityKit.Material {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .white)
        material.roughness = .init(floatLiteral: 0.85)
        material.metallic = .init(floatLiteral: 0.0)
        return material
    }

    /// 占位线框材质：醒目洋红，便于验收辨认缺失资源（契约 §7.1）
    static func placeholderMaterial() -> RealityKit.Material {
        var material = SimpleMaterial()
        material.color = .init(tint: .magenta)
        material.roughness = .init(floatLiteral: 1.0)
        return material
    }
}
