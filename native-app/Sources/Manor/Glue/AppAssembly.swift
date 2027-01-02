import Foundation
import simd
import Combine

// MARK: - 全模块装配（Muse 总协调，契约 v0.5）
//
// 接线总览：
// - M8 StateStore（本地存档，同步客户端待后端地址配置后注入）→ state.changed 经 EventBus 发布；
//   启动按 5 分钟续位规则恢复位置/视角；传送成功回写 lastPlace；位置节流回写。
// - M7 InputController → InputIntentAdapter → InputIntentBus → CameraRig + CharacterController。
// - M7 TeleportManager → CollisionAdapter（M1 SceneContainer.landingCheck）→ teleport.request
//   → M1 AppState 执行 → scene.loaded → TeleportManager 复验/回退。
// - M5 Train/MetroController + M5EventBusBridge 绑定 EventBus 六入四出；渲染循环 step 步进。
// - M9 ManorUpdateManager 绑定 EventBus 更新三事件；更新源地址未配置时不发起网络请求。
// - M3/M4 场景内容由 M2 场景 JSON 经 M1 SceneContainer 数据驱动加载；M6 角色为占位控制器；
//   M10 内存监测由 M1 MemoryMonitor 承担（预算表待 M10 正式交付）。

@MainActor
final class AppAssembly: ObservableObject {
    private weak var appState: AppState?

    let character = CharacterController()
    let stateStore: StateStore
    let updateManager: ManorUpdateManager

    private(set) var inputController: InputController!
    private(set) var teleportManager: TeleportManager!
    private(set) var remoteViewModel: RemoteControlViewModel!
    private(set) var m7Bridge: M7EventBusBridge!

    private var m5Bridge: M5EventBusBridge?
    private var train: TrainController?
    private var metro: MetroController?
    private var inputAdapter: InputIntentAdapter?
    private var intentSubscription: UUID?
    private var persistAccumulator: Float = 0; private var autoDayNight = false; private var dayNightClock: Double = 0
    private var didBootstrap = false

    @Published var hudCameraMode: ManorCameraMode = .fixed
    @Published var powerSave30Fps = false {
        didSet { appState?.sceneContainer.powerSaving = powerSave30Fps }
    }
    @Published var lastUpdateMessage: String?

    init(appState: AppState) {
        self.appState = appState
        self.stateStore = StateStore(localStore: Self.makeLocalStore(), syncClient: nil)
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.updateManager = ManorUpdateManager(
            rootDirectory: library.appendingPathComponent("manor-resources", isDirectory: true),
            currentAppVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
            bus: appState.eventBus
        )
    }

    private static func makeLocalStore() -> LocalSaveStore {
        if let store = try? LocalSaveStore() { return store }
        // 文档目录不可写时的兜底：临时目录（存档不持久，仅保证可启动，契约 §8.1 不崩溃）
        return try! LocalSaveStore(baseDocumentsURL: FileManager.default.temporaryDirectory)
    }

    func bootstrap() {
        guard !didBootstrap, let appState else { return }
        didBootstrap = true
        let bus = appState.eventBus

        // M7 输入链
        let adapter = InputIntentAdapter(bus: appState.inputBus)
        inputAdapter = adapter
        inputController = InputController(intentSink: adapter)
        intentSubscription = appState.inputBus.subscribe { [weak self] intent in
            guard let self, let appState = self.appState else { return }
            appState.cameraRig.consume(intent)
            self.character.consume(intent); if case .interact = intent { appState.sceneContainer.toggleNearestDoor(from: self.character.position) }
            if case .cameraMode(let mode) = intent {
                self.hudCameraMode = InputIntentAdapter.hudMode(from: InputIntentAdapter.m7Mode(from: mode))
                Task { await self.stateStore.update(view: InputIntentAdapter.saveView(from: mode)) }
            }
        }

        // M7 传送链
        m7Bridge = M7EventBusBridge(bus: bus)
        let collision = CollisionAdapter(sceneContainer: appState.sceneContainer)
        teleportManager = TeleportManager(points: Self.loadTeleportPoints(), bridge: m7Bridge, collisionProvider: collision)
        teleportManager.onWriteLastPlace = { [weak self] place in
            Task { await self?.stateStore.update(lastPlace: place) }
        }
        remoteViewModel = RemoteControlViewModel(bridge: m7Bridge)
        m7Bridge.bindListeners(
            onSceneLoaded: { [weak self] sceneId in
                Task { @MainActor in _ = self?.teleportManager.handleSceneLoaded(sceneId: sceneId) }
            },
            onDoorOpened: { _ in },
            onDoorClosed: { _ in },
            onElevatorArrived: { _, _ in },
            onTrainArrived: { _ in },
            onMetroArrived: { _ in },
            onSwimStateChanged: { _ in },
            onStateChanged: { _ in },
            onPerfSample: { _, _ in },
            onUpdateAvailable: { [weak self] v in
                Task { @MainActor in self?.lastUpdateMessage = "发现资源更新 \(v)" }
            },
            onUpdateApplied: { [weak self] v in
                Task { @MainActor in self?.lastUpdateMessage = "资源已更新到 \(v)" }
            },
            onUpdateFailed: { [weak self] v, code, message in
                Task { @MainActor in self?.lastUpdateMessage = "更新 \(v) 失败（\(code)）：\(message)" }
            }
        )

        // M5 交通链
        let train = TrainController(cars: StationSpecLoader.trainCars(), stations: StationSpecLoader.trainStations())
        let metro = MetroController(cars: StationSpecLoader.metroCars(), stations: StationSpecLoader.metroStations())
        self.train = train
        self.metro = metro
        m5Bridge = M5EventBusBridge(bus: bus, train: train, metro: metro)

        // M8 存档链：变化经总线发布；启动续位恢复
        Task {
            await stateStore.setOnChange { fields in
                bus.publishStateChanged(StateChangedPayload(changedFields: fields))
            }
            let saved = await stateStore.current()
            let decision = StateStore.evaluateResume(savedState: saved, updatedAtISO: nil)
            if case .resumeSavedPosition(let state) = decision {
                character.teleport(to: SIMD3<Float>(Float(state.x), Float(state.y), Float(state.z)), yaw: Float(state.yaw))
            }
            appState.cameraRig.setMode(InputIntentAdapter.cameraMode(fromSave: saved.view))
            hudCameraMode = InputIntentAdapter.hudMode(from: InputIntentAdapter.m7Mode(from: appState.cameraRig.mode))
        }

        // M9 更新链：切换后自检钩子（场景可加载性检查，M2 清单到位后细化）
        updateManager.postSwitchSelfCheck = { _ in true }
    }

    func step(deltaTime: Float) {
        guard let appState else { return }
        if appState.cameraRig.mode == .free { appState.cameraRig.applyFreeMove(forward: appState.inputBus.currentMove.vector.y, right: appState.inputBus.currentMove.vector.x, up: 0, deltaTime: deltaTime) } else { character.step(deltaTime: deltaTime, cameraYaw: appState.cameraRig.yaw) }; appState.sceneContainer.updateProtagonist(position: character.position, visible: appState.cameraRig.mode != .firstPerson); if autoDayNight { dayNightClock += Double(deltaTime); appState.sceneContainer.dayNight = Float(0.5 + 0.5 * sin(dayNightClock * 2 * Double.pi / 30)) }
        appState.cameraRig.targetPosition = character.position
        train?.step(dt: Double(deltaTime))
        metro?.step(dt: Double(deltaTime))
        _ = teleportManager?.checkTimeout()
        persistAccumulator += deltaTime
        if persistAccumulator >= 2 {
            persistAccumulator = 0
            let p = character.position
            let yaw = Double(character.yaw)
            Task { await stateStore.updatePosition(x: Double(p.x), y: Double(p.y), z: Double(p.z), yaw: yaw) }
        }
    }

    // MARK: - HUD 数据

    var teleportGroups: [(key: String, label: String, items: [TeleportPointRecord])] {
        let labels = ["b2": "地下二层", "b1": "地下一层", "f1": "一层", "f2": "二层",
                      "f3": "三层", "f4": "四层", "out": "室外"]
        let grouped = Dictionary(grouping: teleportManager?.pointsById.values.map { $0 } ?? []) {
            $0.floor.lowercased()
        }
        return ["b2", "b1", "f1", "f2", "f3", "f4", "out"].compactMap { key in
            guard let items = grouped[key], !items.isEmpty else { return nil }
            return (key: key, label: labels[key] ?? key.uppercased(), items: items.sorted { $0.id < $1.id })
        }
    }

    func requestTeleport(id: String) {
        _ = teleportManager?.requestTeleport(teleportId: id)
    }

    func selectHUDCameraMode(_ mode: ManorCameraMode) {
        hudCameraMode = mode
        inputController?.selectCameraMode(InputIntentAdapter.m7Mode(from: mode))
    }

    

    func handlePhase(_ phase: String) { if phase == "auto" { autoDayNight = true; return }; autoDayNight = false; guard let dayPhase = ManorSaveState.DayPhase(rawValue: phase) else { return }; appState?.sceneContainer.dayNight = phase == "day" ? 1.0 : (phase == "dusk" ? 0.45 : 0.05); Task { await stateStore.update(phase: dayPhase) } }

    func handleCommand(_ command: String) {
        if command == "auto-toggle" {
            inputController?.setAutoControl(!(inputController?.autoControlEnabled ?? false))
        }
    }

    // MARK: - 传送点装载（M2 场景 JSON 全量）

    private static func loadTeleportPoints() -> [TeleportPointRecord] {
        let sceneNames = ["scene-b2", "scene-b1", "scene-f1", "scene-f2", "scene-f3", "scene-f4", "scene-outdoor", "scene-traffic"]
        var records: [TeleportPointRecord] = []
        var seen = Set<String>()
        for name in sceneNames {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "scenes"),
                  let scene = try? SceneData.load(from: url) else { continue }
            for tp in scene.teleportPoints where !seen.contains(tp.id) {
                seen.insert(tp.id)
                records.append(TeleportPointRecord(
                    id: tp.id, name: tp.name, floor: tp.floor, sceneId: scene.sceneId,
                    position: [Double(tp.position.x), Double(tp.position.y), Double(tp.position.z)]
                ))
            }
        }
        return records
    }
}

/// M7 CollisionQueryProvider 的 M1 侧实现（委托 SceneContainer.landingCheck）。
/// TeleportManager 只在主线程（HUD/AppAssembly）调用，故用 assumeIsolated 同步访问 @MainActor 的 SceneContainer。
final class CollisionAdapter: CollisionQueryProvider {
    private weak var sceneContainer: SceneContainer?

    init(sceneContainer: SceneContainer) {
        self.sceneContainer = sceneContainer
    }

    func checkLandingSafety(position: [Double], sceneId: String) -> LandingCheckResult {
        guard position.count == 3, let sceneContainer else {
            return LandingCheckResult(inBounds: false, isOpenSpace: false, hasSolidGround: false)
        }
        let v = Vec3(Float(position[0]), Float(position[1]), Float(position[2]))
        let r = MainActor.assumeIsolated { sceneContainer.landingCheck(position: v) }
        return LandingCheckResult(inBounds: r.inBounds, isOpenSpace: r.isOpenSpace, hasSolidGround: r.hasSolidGround)
    }
}
