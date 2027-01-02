import SwiftUI
import RealityKit
import ARKit
import UIKit

// MARK: - 主视图：RealityView 容器 + 监测条叠加 + 加载状态
//
// iOS 18+ 用 RealityView（SwiftUI 原生）；iOS 16/17 回退 ARView（UIViewRepresentable）。
// 两条路径共用同一 SceneContainer.rootEntity 与 CameraRig.cameraEntity，保证行为一致。
// 手势：单指滑转视角、双指捏合缩放（语义写死，见 CameraRig）。

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var sceneContainer: SceneContainer
    @EnvironmentObject private var memoryMonitor: MemoryMonitor

    @State private var characterPosition = SIMD3<Float>(0, 0, 5)
    @State private var showDiagnostics = false
    @StateObject private var diagnostics = DiagnosticsRecorder()
    @State private var lastDragLocation: CGPoint?
    @State private var lastMagnification: CGFloat = 1

    var body: some View {
        ZStack {
            sceneView
                .ignoresSafeArea()
            .background((sceneContainer.dayNight > 0.75 ? Color(red: 0.62, green: 0.78, blue: 0.92) : (sceneContainer.dayNight > 0.25 ? Color(red: 0.88, green: 0.56, blue: 0.38) : Color(red: 0.07, green: 0.10, blue: 0.20))).ignoresSafeArea())

            // 顶部监测条
            VStack {
                HStack {
                    PerfBarView()
                        .onLongPressGesture { showDiagnostics = true }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                Spacer()
            }

            // 加载状态
            if sceneContainer.isLoading {
                VStack(spacing: 10) {
                    ProgressView(value: sceneContainer.loadProgress)
                        .frame(width: 180)
                    Text("正在加载庄园…")
                        .font(.subheadline)
                }
                .padding(16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }

            // 错误提示（不卡加载页，契约 §8.1）
            if let message = appState.loadErrorMessage {
                VStack {
                    Spacer()
                    Text(message)
                        .font(.footnote)
                        .padding(10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 90)
                }
            }

            // M7 HUD：三行面板 + 摇杆 + 顶部弹窗（Glue/HUDHostView.swift）
            HUDHostView(assembly: appState.assembly)
        }
        .sheet(isPresented: $showDiagnostics) {
            DiagnosticsView()
                .environmentObject(diagnostics)
        }
        .onChange(of: appState.currentSceneId) { sceneId in
            if let sceneId {
                diagnostics.recordSceneAvailable(sceneId: sceneId, availableBytes: memoryMonitor.snapshot.availableBytes)
            }
        }
        .onAppear {
            startRenderLoop()
        }
    }

    // MARK: - 场景视图（双路径）

    @ViewBuilder
    private var sceneView: some View {
        if #available(iOS 18.0, *) {
            RealitySceneView(
                sceneContainer: sceneContainer,
                cameraRig: appState.cameraRig,
                onLookDrag: handleLookDrag,
                onPinch: handlePinch
            )
        } else {
            ARSceneView(
                sceneContainer: sceneContainer,
                cameraRig: appState.cameraRig
            )
            .gesture(lookDragGesture)
            .gesture(pinchGesture)
        }
    }

    private var lookDragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if let last = lastDragLocation {
                    let dx = Float(value.location.x - last.x)
                    let dy = Float(value.location.y - last.y)
                    appState.cameraRig.applyLookDrag(deltaX: dx, deltaY: dy)
                }
                lastDragLocation = value.location
            }
            .onEnded { _ in lastDragLocation = nil }
    }

    private var pinchGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let delta = Float(value / lastMagnification)
                if delta.isFinite && delta > 0 {
                    appState.cameraRig.applyPinchZoom(scale: delta)
                }
                lastMagnification = value
            }
            .onEnded { _ in lastMagnification = 1 }
    }

    private func handleLookDrag(dx: Float, dy: Float) {
        appState.cameraRig.applyLookDrag(deltaX: dx, deltaY: dy)
    }

    private func handlePinch(scale: Float) {
        appState.cameraRig.applyPinchZoom(scale: scale)
    }

    // MARK: - 渲染循环（固定步长逻辑 + 相机/LOD 更新）

    private func startRenderLoop() {
        // 以 CADisplayLink 驱动相机平滑与 LOD；角色移动由 M6 接入后写入 characterPosition
        RenderLoop.shared.start { [weak appState, weak sceneContainer] deltaTime in
            guard let appState, let sceneContainer else { return }
            Task { @MainActor in
                // 角色位置由 M6 角色控制器写入 cameraRig.targetPosition（骨架阶段传送时更新）
                appState.assembly.step(deltaTime: Float(deltaTime))
                appState.cameraRig.update(deltaTime: Float(deltaTime), characterPosition: appState.cameraRig.targetPosition)
                sceneContainer.updateLOD(cameraPosition: appState.cameraRig.cameraPosition)
            }
        }
    }
}

/// 轻量渲染循环（骨架阶段：60Hz 逻辑步进近似，帧时间钳制防跳变）
final class RenderLoop {
    static let shared = RenderLoop()
    private var link: CADisplayLink?
    private var proxy: DisplayLinkProxy?
    private var lastTimestamp: CFTimeInterval = 0
    private var handler: ((CFTimeInterval) -> Void)?

    func start(handler: @escaping (CFTimeInterval) -> Void) {
        self.handler = handler
        guard link == nil else { return }
        let proxy = DisplayLinkProxy { [weak self] timestamp in
            guard let self else { return }
            let delta = self.lastTimestamp > 0 ? min(timestamp - self.lastTimestamp, 0.05) : 1.0 / 60.0
            self.lastTimestamp = timestamp
            self.handler?(delta)
        }
        self.proxy = proxy
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }
}

// MARK: - iOS 18+ RealityView 路径

@available(iOS 18.0, *)
struct RealitySceneView: View {
    let sceneContainer: SceneContainer
    let cameraRig: CameraRig
    var onLookDrag: (Float, Float) -> Void
    var onPinch: (Float) -> Void

    @State private var lastDrag: CGPoint?
    @State private var lastMag: CGFloat = 1

    var body: some View {
        RealityView { content in
            content.camera = .virtual
            let anchor = AnchorEntity(world: .zero)
            anchor.addChild(sceneContainer.rootEntity)
            anchor.addChild(cameraRig.cameraEntity)
            content.add(anchor)
        }
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if let last = lastDrag {
                        onLookDrag(Float(value.location.x - last.x), Float(value.location.y - last.y))
                    }
                    lastDrag = value.location
                }
                .onEnded { _ in lastDrag = nil }
        )
        .gesture(
            MagnificationGesture()
                .onChanged { value in
                    let delta = Float(value / lastMag)
                    if delta.isFinite && delta > 0 { onPinch(delta) }
                    lastMag = value
                }
                .onEnded { _ in lastMag = 1 }
        )
    }
}

// MARK: - iOS 16/17 ARView 回退路径

struct ARSceneView: UIViewRepresentable {
    let sceneContainer: SceneContainer
    let cameraRig: CameraRig

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        arView.environment.background = .color(.init(red: 0.62, green: 0.78, blue: 0.92, alpha: 1))
        arView.renderOptions = [.disableMotionBlur, .disableDepthOfField]
        let anchor = AnchorEntity(world: .zero)
        anchor.addChild(sceneContainer.rootEntity)
        anchor.addChild(cameraRig.cameraEntity)
        arView.scene.addAnchor(anchor)
        context.coordinator.arView = arView
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {
        let t = sceneContainer.dayNight; uiView.environment.background = .color(t > 0.75 ? UIColor(red: 0.62, green: 0.78, blue: 0.92, alpha: 1) : (t > 0.25 ? UIColor(red: 0.88, green: 0.56, blue: 0.38, alpha: 1) : UIColor(red: 0.07, green: 0.10, blue: 0.20, alpha: 1)))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        weak var arView: ARView?
    }
}
