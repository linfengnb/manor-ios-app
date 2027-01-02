import SwiftUI

struct HUDHostView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showTeleport = false
    @State private var showRemote = false
    @State private var panelExpanded = false

    private var assembly: AppAssembly { appState.assembly }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if showTeleport {
                    ManorTopPopupContainer(title: "庄园传送", onClose: { showTeleport = false }) {
                        ManorTeleportListView(groups: assembly.teleportGroups) { teleportId in
                            assembly.requestTeleport(id: teleportId)
                            showTeleport = false
                        }
                    }
                }
                if showRemote {
                    ManorTopPopupContainer(title: "遥控器", onClose: { showRemote = false }) {
                        ManorRemoteControlView(
                            onTVAction: { assembly.m7Bridge.publishRemoteTV(action: $0) },
                            onCurtainAction: { assembly.m7Bridge.publishRemoteCurtain(curtainId: "f4-living-curtain", action: $0) },
                            onLightBrightness: { assembly.m7Bridge.publishRemoteLight(lightId: "f4-living-light", action: "setBrightness", brightness: $0) },
                            onCinemaPreset: { assembly.remoteViewModel.activateF4CinemaPreset() }
                        )
                    }
                }
                Spacer()
            }
            VStack(spacing: 12) {
                Spacer()
                HStack(alignment: .bottom) {
                    ManorJoystickView(radius: UIDevice.current.userInterfaceIdiom == .pad ? 80 : 64) { dx, forward in
                        assembly.inputController.handleJoystick(rawRight: dx, rawForward: forward)
                    }
                    Spacer()
                    VStack(spacing: 10) {
                        Button("互动") { assembly.inputController.handleInteract(targetNodeId: nil, kind: .generic) }
                            .buttonStyle(.borderedProminent)
                        Button("跳跃") { assembly.inputController.handleJump(pressed: true) }
                            .buttonStyle(.bordered)
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 0)
                                    .onEnded { _ in assembly.inputController.handleJump(pressed: false) }
                            )
                    }
                }
                .padding(.horizontal, 16)
                if panelExpanded {
                    ManorBottomPanelView(
                        activeCameraMode: assembly.hudCameraMode,
                        powerSave30Fps: Binding(
                            get: { assembly.powerSave30Fps },
                            set: { assembly.powerSave30Fps = $0 }
                        ),
                        onSelectCameraMode: { assembly.selectHUDCameraMode($0) },
                        onSelectCommand: { assembly.handleCommand($0) },
                        onSelectMood: { assembly.handleMood($0) },
                        onSelectPhase: { assembly.handlePhase($0) },
                        onOpenTeleport: { showTeleport = true; showRemote = false },
                        onOpenRemote: { showRemote = true; showTeleport = false }
                    )
                }
                HStack {
                    Spacer()
                    Button {
                        withAnimation { panelExpanded.toggle() }
                    } label: {
                        Image(systemName: panelExpanded ? "xmark" : "ellipsis")
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
    }
}
