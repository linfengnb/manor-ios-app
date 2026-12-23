import Foundation
import SwiftUI
import UIKit

// MARK: - 诊断自检（全能签定版 2026-12-19 §3）
//
// 真机验收时直接读数，不靠感觉：
// 1. increased-memory-limit 是否真生效（以启动预算估算判定，不读打包文件）
// 2. 启动时与最重场景（F1 大厅/室外全景）的可用内存余量
// 3. 判档结果与依据
// 4. 连续运行记录（启动时刻起算，闪退后靠日志文件续读）
// 入口：监测条长按打开（ContentView 接入）；日志写入 Documents/diagnostics.log 可导出。

@MainActor
final class DiagnosticsRecorder: ObservableObject {
    @Published private(set) var lines: [String] = []

    private let launchDate = Date()
    private var heaviestSceneAvailable: [String: Int64] = [:]

    private var logURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("diagnostics.log")
    }

    func record(_ text: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(text)"
        lines.append(line)
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
        if let data = (line + "\n").data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logURL.path) {
                if let handle = try? FileHandle(forWritingTo: logURL) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    try? handle.close()
                }
            } else {
                try? data.write(to: logURL)
            }
        }
    }

    /// 场景加载完成时记录余量（最重场景取最小余量）
    func recordSceneAvailable(sceneId: String, availableBytes: Int64) {
        let previous = heaviestSceneAvailable[sceneId] ?? .max
        heaviestSceneAvailable[sceneId] = min(previous, availableBytes)
        record("场景 \(sceneId) 可用余量 \(MemoryMonitor.formatMB(availableBytes))")
    }

    func sceneAvailable(sceneId: String) -> Int64? { heaviestSceneAvailable[sceneId] }

    var uptimeText: String {
        let seconds = Int(Date().timeIntervalSince(launchDate))
        return "\(seconds / 3600) 小时 \((seconds % 3600) / 60) 分 \(seconds % 60) 秒"
    }

    var logFileURL: URL { logURL }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var monitor: MemoryMonitor
    @EnvironmentObject private var diagnostics: DiagnosticsRecorder
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("授权与判档") {
                    row("increased-memory-limit", monitor.snapshot.entitlementEffective ? "已生效（true）" : "未生效（false）")
                    row("当前档位", monitor.snapshot.tier.label)
                    row("启动预算估算", MemoryMonitor.formatMB(monitor.snapshot.launchBudgetBytes))
                    row("判档依据", monitor.snapshot.tierBasis)
                    if !monitor.snapshot.entitlementEffective {
                        Text("证书文件签名大概率不带此能力。可选增强：改用个人 Apple ID 通道装一次后，用 GetMoreRam 给 App ID 开通 Increased Memory Limit，再用同一 IPA 覆盖重装；开通后重启 App 看本页是否变 true。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("内存余量") {
                    row("当前可用", MemoryMonitor.formatMB(monitor.snapshot.availableBytes))
                    row("当前占用", MemoryMonitor.formatMB(monitor.snapshot.footprintBytes))
                    row("峰值占用", MemoryMonitor.formatMB(monitor.snapshot.peakFootprintBytes))
                    row("档位峰值红线", MemoryMonitor.formatMB(monitor.snapshot.tier.peakRedlineBytes))
                    row("档位稳态预算", MemoryMonitor.formatMB(monitor.snapshot.tier.steadyBudgetBytes))
                    if let f1 = diagnostics.sceneAvailable(sceneId: "f1") {
                        row("F1 大厅最小余量", MemoryMonitor.formatMB(f1))
                    }
                    if let out = diagnostics.sceneAvailable(sceneId: "out") {
                        row("室外全景最小余量", MemoryMonitor.formatMB(out))
                    }
                }
                Section("运行") {
                    row("连续运行", diagnostics.uptimeText)
                    row("帧率", String(format: "%.0f FPS", monitor.snapshot.fps))
                    row("帧时间 p95", String(format: "%.1f ms", monitor.snapshot.frameTimeMs))
                    row("压力档位", monitor.snapshot.pressure.label)
                    row("温度状态", monitor.snapshot.thermalState)
                }
                Section("诊断日志") {
                    ForEach(Array(diagnostics.lines.suffix(50).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption.monospaced())
                    }
                    ShareLink(item: diagnostics.logFileURL) {
                        Label("导出诊断日志", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .navigationTitle("诊断自检")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
