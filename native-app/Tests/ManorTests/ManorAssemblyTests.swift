import XCTest
@testable import Manor

final class ManorAssemblyTests: XCTestCase {

    // MARK: - EventBus（M1）

    func testEventBusTeleportRoundtrip() {
        let bus = EventBus()
        var received: String?
        let sub = bus.subscribeTeleportRequest { received = $0.teleportId }
        bus.publishTeleportRequest(TeleportRequestPayload(teleportId: "tp-f1-hall"))
        XCTAssertEqual(received, "tp-f1-hall")
        sub.cancel()
        bus.publishTeleportRequest(TeleportRequestPayload(teleportId: "tp-other"))
        XCTAssertEqual(received, "tp-f1-hall")
    }

    func testEventBusMetroEvents() {
        let bus = EventBus()
        var called: String?
        let sub = bus.subscribeMetroCall { called = $0.stationId }
        bus.publishMetroCall(MetroCallPayload(stationId: "southSM", source: "panel"))
        XCTAssertEqual(called, "southSM")
        sub.cancel()
    }

    // MARK: - 输入适配（Glue，词表映射写死）

    func testCameraModeMapping() {
        XCTAssertEqual(InputIntentAdapter.cameraMode(from: .fixed), .follow)
        XCTAssertEqual(InputIntentAdapter.cameraMode(from: .first), .firstPerson)
        XCTAssertEqual(InputIntentAdapter.cameraMode(from: .free), .free)
        XCTAssertEqual(InputIntentAdapter.m7Mode(from: .follow), .fixed)
        XCTAssertEqual(InputIntentAdapter.cameraMode(fromSave: .fixed), .follow)
    }

    @MainActor
    func testAdapterRejectsNonFiniteZoom() {
        let bus = InputIntentBus()
        var zooms: [Float] = []
        _ = bus.subscribe { intent in
            if case .zoom(let z) = intent { zooms.append(z.scale) }
        }
        let adapter = InputIntentAdapter(bus: bus)
        adapter.publishZoom(scale: .nan)
        adapter.publishZoom(scale: .infinity)
        adapter.publishZoom(scale: 1.5)
        XCTAssertEqual(zooms, [1.5])
    }

    // MARK: - M5 地铁门覆盖（26m 站台尾两节不开，38m 全开）

    func testMetroDoorCoverage() {
        let metro = MetroController(cars: StationSpecLoader.metroCars(), stations: StationSpecLoader.metroStations())
        let south = metro.stations.first { $0.id == "southSM" }!
        let covered26 = metro.computeDoorCoverage(at: south).filter { $0.coveredByPlatform }
        XCTAssertEqual(covered26.count, 3)
        let east = metro.stations.first { $0.id == "houseEM" }!
        let covered38 = metro.computeDoorCoverage(at: east).filter { $0.coveredByPlatform }
        XCTAssertEqual(covered38.count, 5)
        XCTAssertNil(metro.resolvePlatform(for: "hub"))
    }

    // MARK: - M7 传送拒绝不安全落点

    private final class UnsafeProvider: CollisionQueryProvider {
        func checkLandingSafety(position: [Double], sceneId: String) -> LandingCheckResult {
            LandingCheckResult(inBounds: true, isOpenSpace: false, hasSolidGround: true)
        }
    }

    func testTeleportRejectsUnsafeLanding() {
        let bus = EventBus()
        let bridge = M7EventBusBridge(bus: bus)
        let manager = TeleportManager(
            points: [TeleportPointRecord(id: "tp-x", name: "测试点", floor: "F1", sceneId: "f1", position: [0, 0, 0])],
            bridge: bridge,
            collisionProvider: UnsafeProvider()
        )
        let result = manager.requestTeleport(teleportId: "tp-x")
        if case .rejectedUnsafeLanding = result {
            // 通过
        } else {
            XCTFail("不安全落点应被拒绝，实际：\(result)")
        }
    }

    // MARK: - M9 版本比较

    func testVersionCompare() {
        XCTAssertTrue(ManorUpdateManager.isAppVersion("1.10.0", atLeast: "1.9.9"))
        XCTAssertFalse(ManorUpdateManager.isAppVersion("1.9.9", atLeast: "1.10.0"))
        let a = ManorUpdateManager.resourceVersionSortKey("2026.12.20-2")
        let b = ManorUpdateManager.resourceVersionSortKey("2026.12.20-10")
        XCTAssertTrue(a.3 < b.3)
    }

    // MARK: - M8 续位规则

    func testResumeRule() {
        let state = ManorSaveState.defaultState
        let recent = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))
        if case .resumeSavedPosition = StateStore.evaluateResume(savedState: state, updatedAtISO: recent) {
            // 通过
        } else {
            XCTFail("5 分钟内应续位")
        }
        let old = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        if case .spawnOriginWithResumeButton = StateStore.evaluateResume(savedState: state, updatedAtISO: old) {
            // 通过
        } else {
            XCTFail("超过 5 分钟应出生点+续位按钮")
        }
    }
}
