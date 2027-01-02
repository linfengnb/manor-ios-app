import SwiftUI

/// 庄园原生 App 入口。
/// 依据契约 v0.3：SwiftUI 外壳 + RealityKit 渲染，iOS 16+，iPhone + iPad 通用。
/// 启动注入（契约 §2 子集）由 M8 在后续阶段经 AppState 注入，本骨架先用默认值。
@main
struct ManorApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .environmentObject(appState.eventBus)
                .environmentObject(appState.memoryMonitor)
                .environmentObject(appState.sceneContainer)
                .onAppear {
                    appState.bootstrap()
                }
        }
    }
}

/// 全局应用状态：持有事件总线、场景容器、资源仓库、相机与内存监测。
/// 各模块只经 EventBus 通信，禁止跨模块直调内部方法（契约 §5）。
@MainActor
final class AppState: ObservableObject {
    let eventBus = EventBus()
    let resourceStore = ResourceStore()
    let memoryMonitor = MemoryMonitor()
    let sceneContainer: SceneContainer
    let cameraRig = CameraRig()
    let inputBus = InputIntentBus()
    private(set) var assembly: AppAssembly!

    @Published var isBootstrapped = false
    @Published var currentSceneId: String?
    @Published var loadErrorMessage: String?

    private var cancellables: [EventBus.Subscription] = []

    init() {
        self.sceneContainer = SceneContainer(resourceStore: resourceStore, eventBus: eventBus)
        self.assembly = AppAssembly(appState: self)
    }

    func bootstrap() {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        // 订阅传送请求：M7 发布 teleport.request，M1 执行并回 scene.loaded（契约 §5）
        cancellables.append(
            eventBus.subscribeTeleportRequest { [weak self] payload in
                Task { @MainActor in
                    await self?.handleTeleport(payload.teleportId)
                }
            }
        )

        // 订阅存档变化：相机模式/昼夜变化时应用（M8 发布 state.changed）
        cancellables.append(
            eventBus.subscribeStateChanged { [weak self] payload in
                Task { @MainActor in
                    self?.handleStateChanged(payload.changedFields)
                }
            }
        )

        // 内存监测开始采样，perf.sample 经总线发布（契约 §5/§7.4，每秒节流）
        memoryMonitor.start(eventBus: eventBus, resourceStore: resourceStore)

        // 装配 M5/M7/M8/M9 与角色占位控制器（联调接线见 Glue/AppAssembly.swift）
        assembly.bootstrap()

        // 启动加载默认场景：优先 bundle 内样本，缺失则空场景兜底（契约 §8.1 不崩溃）
        Task { @MainActor in
            await loadInitialScene()
        }
    }

    private func loadInitialScene() async {
        if let url = Bundle.main.url(forResource: "scene-f1", withExtension: "json", subdirectory: "scenes")
            ?? Bundle.main.url(forResource: "scene-f1-sample", withExtension: "json", subdirectory: "scenes")
            ?? Bundle.main.url(forResource: "scene-f1-sample", withExtension: "json") {
            do {
                let scene = try SceneData.load(from: url)
                await sceneContainer.load(scene: scene)
                currentSceneId = scene.sceneId; loadErrorMessage = nil; await handleTeleport("tp-f1-hall"); cameraRig.yaw = .pi; cameraRig.pitch = -0.35; cameraRig.distance = 10; return
            } catch {
                loadErrorMessage = "样本场景加载失败，已进入空场景：\(error.localizedDescription)"
            }
        }
        // 空场景兜底：保证可进入、可走动，不卡加载页（契约 §8.1 第 4 条）
        let empty = SceneFile.empty(sceneId: "empty")
        await sceneContainer.load(scene: empty)
        currentSceneId = empty.sceneId
    }

    private func handleTeleport(_ teleportId: String) async {
        guard let point = sceneContainer.teleportPoint(id: teleportId) else {
            if let sceneId = assembly.teleportManager?.pointsById[teleportId]?.sceneId, sceneId != currentSceneId { let fileId = sceneId == "out" ? "outdoor" : sceneId; if let url = Bundle.main.url(forResource: "scene-\(fileId)", withExtension: "json", subdirectory: "scenes") ?? Bundle.main.url(forResource: "scene-\(fileId)", withExtension: "json") { await loadScene(from: url); await handleTeleport(teleportId); return } }; loadErrorMessage = "传送点不存在：\(teleportId)"
            return
        }
        // 落点净空检测：半径 1.5m 内有非 trigger 碰撞体则偏移（契约 §7.1）
        let safe = sceneContainer.safeLanding(for: point)
        cameraRig.teleport(to: safe.position, yaw: safe.yaw)
        assembly.character.teleport(to: safe.position.simd, yaw: safe.yaw)
        if let sceneId = currentSceneId {
            eventBus.publishSceneLoaded(.init(sceneId: sceneId))
        }
    }

    private func handleStateChanged(_ fields: [String]) {
        // M8 联调后在此应用 cameraMode / dayNight；骨架阶段仅记录
        if fields.contains("cameraMode") || fields.contains("view") {
            // 具体模式值由 M8 注入通道提供，骨架保留接口
        }
    }

    func loadScene(from url: URL) async {
        do {
            let scene = try SceneData.load(from: url)
            await sceneContainer.load(scene: scene)
            currentSceneId = scene.sceneId
            loadErrorMessage = nil
        } catch {
            loadErrorMessage = "场景加载失败：\(error.localizedDescription)"
        }
    }
}
