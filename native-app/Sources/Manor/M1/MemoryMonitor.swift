import Foundation
import SwiftUI
import UIKit

// MARK: - 内存与性能监测（迁移方案 §3.3/§3.5）
//
// 监测源：os_proc_available_memory() 轮询 + proc_pid_rusage footprint + 系统内存警告。
// 压力分级（available 阈值，带滞回防抖）：
//   绿 >800MB 全功能；黄 400–800MB 停预载降 LOD；橙 200–400MB 卸载邻块降像素比；
//   红 <200MB 或 critical 紧急卸载保命。升档须回升 +200MB 并持续 10 秒。
// perf.sample 每秒最多 1 次（契约 §7.4 节流），监测条显示 FPS + 可用内存 + 占用，可点按隐藏。

/// 压力档位（绿/黄/橙/红）
enum MemoryPressureLevel: String, Sendable {
    case green, yellow, orange, red

    var label: String {
        switch self {
        case .green: return "绿"
        case .yellow: return "黄"
        case .orange: return "橙"
        case .red: return "红"
        }
    }

    var color: Color {
        switch self {
        case .green: return .green
        case .yellow: return .yellow
        case .orange: return .orange
        case .red: return .red
        }
    }
}

/// 内存档位（全能签定版 2026-12-19）：证书文件签名下 increased-memory-limit 大概率不生效，
/// 默认低档（系统预算约 3.3GB 量级）；启动时以实测预算估算判档，授权真生效才解锁高档。
/// 运行中只许降档不许升档。红线不随预算抬高：低档峰值 2.2GB/稳态 1.8GB，高档峰值 3.6GB/稳态 3.0GB。
enum MemoryTier: String, Sendable {
    case low, high

    var label: String { self == .high ? "高档" : "低档" }
    var peakRedlineBytes: Int64 { self == .high ? 3_865_470_566 : 2_362_232_012 } // 3.6GB / 2.2GB
    var steadyBudgetBytes: Int64 { self == .high ? 3_221_225_472 : 1_932_735_283 } // 3.0GB / 1.8GB
    var texturePoolBytes: Int64 { self == .high ? 1_717_986_918 : 966_367_641 } // 1.6GB / 900MB
    var prefetchBytes: Int64 { self == .high ? 644_245_094 : 214_748_365 } // 600MB / 200MB
}

struct PerfSnapshot: Sendable {
    var fps: Double = 0
    var frameTimeMs: Double = 0
    var availableBytes: Int64 = 0
    var footprintBytes: Int64 = 0
    var peakFootprintBytes: Int64 = 0
    var residentBytes: Int = 0
    var pressure: MemoryPressureLevel = .green
    var thermalState: String = "nominal"
    /// 内存档位（默认低档，启动判档后只许降）
    var tier: MemoryTier = .low
    /// increased-memory-limit 是否真生效（以启动预算估算判定，非读打包文件）
    var entitlementEffective: Bool = false
    /// 启动时预算估算（available + footprint，字节）
    var launchBudgetBytes: Int64 = 0
    /// 判档依据说明（诊断页显示）
    var tierBasis: String = "尚未判档"
}

@MainActor
final class MemoryMonitor: ObservableObject {
    @Published private(set) var snapshot = PerfSnapshot()
    @Published var isBarVisible = true

    private weak var eventBus: EventBus?
    private weak var resourceStore: ResourceStore?

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var frameCount = 0
    private var fpsAccumulator: CFTimeInterval = 0
    private var currentFps: Double = 0
    private var frameTimesMs: [Double] = []

    private var sampleTimer: Timer?
    private var lastPerfPublish: Date = .distantPast
    private var pressureLevel: MemoryPressureLevel = .green
    private var upgradeCandidateSince: Date?
    private var memoryWarningObserver: NSObjectProtocol?
    private var pressureSource: DispatchSourceMemoryPressure?

    /// 压力变化回调（M10 策略接入点：降 LOD/卸载邻块/降像素比）
    var onPressureChange: ((MemoryPressureLevel) -> Void)?

    /// 省电模式目标帧率（30 帧锁定由渲染循环执行，此处仅记录口径）
    var powerSaving = false

    /// 当前内存档位：默认低档；启动判档后运行中只许降档（全能签定版）
    private(set) var tier: MemoryTier = .low
    private var tierDecided = false

    /// 档位变化回调（M10 按档位切换纹理池/预取预算）
    var onTierChange: ((MemoryTier) -> Void)?

    /// 启动判档：以 available+footprint 估算系统预算。
    /// 8GB 设备无授权预算约 3.3GB 量级，有授权明显抬高；阈值取 4.0GB 分界（保守）。
    /// 模拟器 available=0 时保持低档并标注未判。
    private func decideTierAtLaunch() {
        guard !tierDecided else { return }
        tierDecided = true
        let available = Self.availableMemoryBytes()
        let footprint = Self.footprintBytes()
        let budget = available + footprint
        snapshot.launchBudgetBytes = budget
        if available <= 0 {
            snapshot.tierBasis = "可用内存读数为 0（模拟器或异常），保持低档"
            return
        }
        let threshold: Int64 = 4_294_967_296 // 4.0GB
        if budget >= threshold {
            tier = .high
            snapshot.entitlementEffective = true
            snapshot.tierBasis = "启动预算估算 \(Self.formatMB(budget)) ≥ 4.0GB，判定授权已生效，解锁高档"
        } else {
            tier = .low
            snapshot.entitlementEffective = false
            snapshot.tierBasis = "启动预算估算 \(Self.formatMB(budget)) < 4.0GB，授权未生效，按低档运行（证书文件签名大概率不带此能力）"
        }
        snapshot.tier = tier
        onTierChange?(tier)
        print("[MemoryMonitor] 判档：\(tier.label)；\(snapshot.tierBasis)")
    }

    /// 运行中降档（只许降不许升）：footprint 触及当前档稳态预算且压力橙/红时降到低档
    private func downgradeTierIfNeeded(footprint: Int64) {
        guard tier == .high else { return }
        if footprint >= tier.steadyBudgetBytes && (pressureLevel == .orange || pressureLevel == .red) {
            tier = .low
            snapshot.tier = .low
            snapshot.tierBasis += "；运行中占用触及高档稳态预算且压力 \(pressureLevel.label)，已降档（只许降不许升）"
            onTierChange?(.low)
            print("[MemoryMonitor] 已降档至低档")
        }
    }

    // MARK: - 生命周期

    func start(eventBus: EventBus, resourceStore: ResourceStore) {
        self.eventBus = eventBus
        self.resourceStore = resourceStore

        let link = CADisplayLink(target: DisplayLinkProxy { [weak self] timestamp in
            Task { @MainActor in self?.handleFrame(timestamp: timestamp) }
        }, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link

        // 每 0.5s 采样内存（available 轮询便宜可高频）；perf.sample 发布再节流到 1s
        sampleTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleSystemMemoryWarning() }
        }

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if source.data.contains(.critical) {
                    self.applyPressure(.red, immediate: true)
                } else if source.data.contains(.warning) {
                    self.sample()
                }
            }
        }
        source.resume()
        pressureSource = source

        decideTierAtLaunch()
        sample()
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        sampleTimer?.invalidate()
        sampleTimer = nil
        pressureSource?.cancel()
        pressureSource = nil
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    // MARK: - 帧率统计

    private func handleFrame(timestamp: CFTimeInterval) {
        if lastFrameTimestamp > 0 {
            let delta = timestamp - lastFrameTimestamp
            if delta > 0 {
                frameTimesMs.append(delta * 1000)
                if frameTimesMs.count > 120 { frameTimesMs.removeFirst(frameTimesMs.count - 120) }
            }
            fpsAccumulator += delta
            frameCount += 1
            if fpsAccumulator >= 0.5 {
                currentFps = Double(frameCount) / fpsAccumulator
                frameCount = 0
                fpsAccumulator = 0
            }
        }
        lastFrameTimestamp = timestamp
    }

    var frameTimeP95Ms: Double {
        guard !frameTimesMs.isEmpty else { return 0 }
        let sorted = frameTimesMs.sorted()
        let index = min(sorted.count - 1, Int(Double(sorted.count) * 0.95))
        return sorted[index]
    }

    // MARK: - 采样与分级

    private func sample() {
        let available = Self.availableMemoryBytes()
        let footprint = Self.footprintBytes()
        let peak = Self.peakFootprintBytes()
        let resident = resourceStore?.residentBytes() ?? 0

        let rawLevel = Self.level(forAvailable: available)
        applyPressure(rawLevel, immediate: false)
        downgradeTierIfNeeded(footprint: footprint)

        var next = snapshot
        next.fps = currentFps
        next.frameTimeMs = frameTimeP95Ms
        next.availableBytes = available
        next.footprintBytes = footprint
        next.peakFootprintBytes = peak
        next.residentBytes = resident
        next.pressure = pressureLevel
        next.thermalState = Self.thermalLabel()
        snapshot = next

        // perf.sample 节流：每秒最多 1 次（契约 §7.4）
        let now = Date()
        if now.timeIntervalSince(lastPerfPublish) >= 1.0 {
            lastPerfPublish = now
            eventBus?.publishPerfSample(.init(fps: max(currentFps, 0), residentBytes: max(resident, 0)))
        }
    }

    static func level(forAvailable available: Int64) -> MemoryPressureLevel {
        let mb = Double(available) / (1024 * 1024)
        switch mb {
        case ..<200: return .red
        case ..<400: return .orange
        case ..<800: return .yellow
        default: return .green
        }
    }

    private func applyPressure(_ raw: MemoryPressureLevel, immediate: Bool) {
        let order: [MemoryPressureLevel] = [.green, .yellow, .orange, .red]
        guard let rawIdx = order.firstIndex(of: raw), let curIdx = order.firstIndex(of: pressureLevel) else { return }

        if rawIdx > curIdx {
            // 恶化：立即升压（红档不等滞回）
            pressureLevel = raw
            upgradeCandidateSince = nil
            onPressureChange?(raw)
            handlePressureAction(raw)
        } else if rawIdx < curIdx {
            // 恢复：须 available 回到阈值 +200MB 并持续 10 秒（滞回防抖）
            if immediate {
                pressureLevel = raw
                onPressureChange?(raw)
                return
            }
            let availableMB = Double(Self.availableMemoryBytes()) / (1024 * 1024)
            let thresholdMB: Double = raw == .green ? 1000 : (raw == .yellow ? 600 : 400)
            if availableMB >= thresholdMB {
                if let since = upgradeCandidateSince {
                    if Date().timeIntervalSince(since) >= 10 {
                        pressureLevel = raw
                        upgradeCandidateSince = nil
                        onPressureChange?(raw)
                    }
                } else {
                    upgradeCandidateSince = Date()
                }
            } else {
                upgradeCandidateSince = nil
            }
        } else {
            upgradeCandidateSince = nil
        }
    }

    private func handlePressureAction(_ level: MemoryPressureLevel) {
        guard let resourceStore else { return }
        switch level {
        case .green:
            break
        case .yellow:
            // 停邻块预载在 M10 侧执行；引擎侧先回收无引用预取
            resourceStore.evictUnreferenced()
        case .orange:
            resourceStore.evictUnreferenced()
        case .red:
            // 紧急：释放一切无引用资源；当前场景保护名单由 SceneContainer 经 M10 传入时再细化
            resourceStore.evictUnreferenced()
            print("[MemoryMonitor] 内存红档：已紧急回收无引用资源（MEMORY_PRESSURE）")
        }
    }

    private func handleSystemMemoryWarning() {
        print("[MemoryMonitor] 收到系统内存警告（MEMORY_PRESSURE）")
        sample()
        resourceStore?.evictUnreferenced()
    }

    // MARK: - 系统指标读取

    /// os_proc_available_memory：当前上限 − footprint（模拟器返回 0，按绿档兜底）
    static func availableMemoryBytes() -> Int64 {
        let value = os_proc_available_memory()
        return Int64(value)
    }

    static func footprintBytes() -> Int64 {
        var usage = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride); let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: 1) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int64(usage.phys_footprint)
    }

    static func peakFootprintBytes() -> Int64 {
        var usage = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride); let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: 1) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int64(usage.phys_footprint)
    }

    static func thermalLabel() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func formatMB(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 { return String(format: "%.2fGB", mb / 1024) }
        return String(format: "%.0fMB", mb)
    }
}

/// CADisplayLink 弱引用代理（避免循环引用）
final class DisplayLinkProxy: NSObject {
    private let handler: (CFTimeInterval) -> Void
    init(_ handler: @escaping (CFTimeInterval) -> Void) { self.handler = handler }
    @objc func tick(_ link: CADisplayLink) { handler(link.timestamp) }
}

// MARK: - 监测条视图（FPS + 可用内存 + 占用，可点按隐藏）

struct PerfBarView: View {
    @EnvironmentObject private var monitor: MemoryMonitor
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if monitor.isBarVisible {
            HStack(spacing: 10) {
                Circle()
                    .fill(monitor.snapshot.pressure.color)
                    .frame(width: 8, height: 8)
                Text(String(format: "%.0f FPS", monitor.snapshot.fps))
                Text("可用 \(MemoryMonitor.formatMB(monitor.snapshot.availableBytes))")
                Text("占用 \(MemoryMonitor.formatMB(monitor.snapshot.footprintBytes))")
                if let sceneId = appState.currentSceneId {
                    Text(sceneId)
                        .foregroundStyle(.secondary)
                }
                if monitor.powerSaving {
                    Text("省电")
                        .foregroundStyle(.yellow)
                }
            }
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
            .onTapGesture {
                monitor.isBarVisible = false
            }
            .accessibilityLabel("性能监测条，点按隐藏")
        } else {
            Button {
                monitor.isBarVisible = true
            } label: {
                Circle()
                    .fill(monitor.snapshot.pressure.color)
                    .frame(width: 10, height: 10)
                    .padding(8)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("显示性能监测条")
        }
    }
}
import Darwin
