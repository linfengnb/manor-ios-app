// M7 交互、传送与 UI — SwiftUI 顶部弹窗、传送列表、遥控器、摇杆与三行控制条（纯简体中文，依据契约 v0.5）
// 严审 R4/R7 已修：所有弹窗面板统一顶部贴边弹出；补齐三档视角(first/fixed/free)、7组传送+搜索、遥控器三组控件、虚拟摇杆与设置项

#if canImport(SwiftUI)
import SwiftUI

public enum ManorCameraMode: String, CaseIterable, Sendable {
    case first = "第一人称"
    case fixed = "第三人称"
    case free = "自由视角"

    public var intentValue: String {
        switch self {
        case .first: return "first"
        case .fixed: return "fixed"
        case .free: return "free"
        }
    }
}

/// 顶部贴边弹窗容器（契约 v0.5 §3，不压底部控制行与摇杆）
public struct ManorTopPopupContainer<Content: View>: View {
    public let title: String
    public let onClose: () -> Void
    public let content: () -> Content

    public init(title: String, onClose: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.onClose = onClose
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("收起") { onClose() }
            }
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// 7 组传送列表 + 搜索视图（置于顶部弹窗容器内）
public struct ManorTeleportListView: View {
    public let groups: [(key: String, label: String, items: [TeleportPointRecord])]
    @State private var searchText: String = ""
    @State private var selectedGroup: String = "f1"
    public let onSelectTeleport: (String) -> Void

    public init(groups: [(key: String, label: String, items: [TeleportPointRecord])], onSelectTeleport: @escaping (String) -> Void) {
        self.groups = groups
        self.onSelectTeleport = onSelectTeleport
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("搜索传送点名称", text: $searchText)
                .textFieldStyle(.roundedBorder)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(groups, id: \.key) { g in
                        Button(g.label) { selectedGroup = g.key }
                            .buttonStyle(.bordered)
                    }
                }
            }
            let activeItems = groups.first(where: { $0.key == selectedGroup })?.items ?? []
            let filtered = searchText.isEmpty ? activeItems : groups.flatMap(\.items).filter { $0.name.contains(searchText) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(filtered, id: \.id) { tp in
                        Button(tp.name) { onSelectTeleport(tp.id) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 160)
        }
    }
}

/// 遥控器三组控件视图（电视 / 窗帘 / 灯光，置于顶部弹窗容器内）
public struct ManorRemoteControlView: View {
    public let onTVAction: (String) -> Void
    public let onCurtainAction: (String) -> Void
    public let onLightBrightness: (Double) -> Void
    public let onCinemaPreset: () -> Void
    @State private var brightness: Double = 0.8

    public init(
        onTVAction: @escaping (String) -> Void,
        onCurtainAction: @escaping (String) -> Void,
        onLightBrightness: @escaping (Double) -> Void,
        onCinemaPreset: @escaping () -> Void
    ) {
        self.onTVAction = onTVAction
        self.onCurtainAction = onCurtainAction
        self.onLightBrightness = onLightBrightness
        self.onCinemaPreset = onCinemaPreset
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("电视").bold()
                Button("开关") { onTVAction("power") }
                Button("下一频道") { onTVAction("channelNext") }
                Button("一键观影") { onCinemaPreset() }
            }
            HStack {
                Text("窗帘").bold()
                Button("打开") { onCurtainAction("open") }
                Button("关闭") { onCurtainAction("close") }
            }
            HStack {
                Text("灯光").bold()
                Slider(value: $brightness, in: 0...1) { _ in onLightBrightness(brightness) }
            }
        }
    }
}

/// 虚拟摇杆视图（推前进 > 0，拉后退 < 0，支持 iPhone 64pt / iPad 80pt）
public struct ManorJoystickView: View {
    public let radius: CGFloat
    public let onDragVector: (Double, Double) -> Void
    @State private var knobOffset: CGSize = .zero

    public init(radius: CGFloat = 64, onDragVector: @escaping (Double, Double) -> Void) {
        self.radius = radius
        self.onDragVector = onDragVector
    }

    public var body: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial).frame(width: radius * 2, height: radius * 2)
            Circle().fill(.primary.opacity(0.65)).frame(width: radius * 0.7, height: radius * 0.7)
                .offset(knobOffset)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dx = max(-radius, min(radius, value.translation.width))
                    let dy = max(-radius, min(radius, value.translation.height))
                    knobOffset = CGSize(width: dx, height: dy)
                    // 屏幕向上推 translation.height < 0，取负使 forward > 0（推前进拉后退）
                    onDragVector(Double(dx / radius), Double(-dy / radius))
                }
                .onEnded { _ in
                    knobOffset = .zero
                    onDragVector(0.0, 0.0)
                }
        )
    }
}

/// 底部三行控制条（指挥 / 心情 / 设置，含三视角与省电开关）
public struct ManorBottomPanelView: View {
    public let activeCameraMode: ManorCameraMode
    @Binding public var powerSave30Fps: Bool
    public let onSelectCameraMode: (ManorCameraMode) -> Void
    public let onSelectCommand: (String) -> Void
    public let onSelectMood: (Int) -> Void
    public let onSelectPhase: (String) -> Void
    public let onOpenTeleport: () -> Void
    public let onOpenRemote: () -> Void

    public init(
        activeCameraMode: ManorCameraMode = .first,
        powerSave30Fps: Binding<Bool>,
        onSelectCameraMode: @escaping (ManorCameraMode) -> Void,
        onSelectCommand: @escaping (String) -> Void,
        onSelectMood: @escaping (Int) -> Void,
        onSelectPhase: @escaping (String) -> Void,
        onOpenTeleport: @escaping () -> Void,
        onOpenRemote: @escaping () -> Void
    ) {
        self.activeCameraMode = activeCameraMode
        self._powerSave30Fps = powerSave30Fps
        self.onSelectCameraMode = onSelectCameraMode
        self.onSelectCommand = onSelectCommand
        self.onSelectMood = onSelectMood
        self.onSelectPhase = onSelectPhase
        self.onOpenTeleport = onOpenTeleport
        self.onOpenRemote = onOpenRemote
    }

    public var body: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) {
                Text("指挥").font(.caption).bold().frame(width: 36)
                Button("庄园传送") { onOpenTeleport() }
                Button("遥控器") { onOpenRemote() }
                ForEach(ManorCameraMode.allCases, id: \.self) { mode in
                    Button(mode.rawValue) { onSelectCameraMode(mode) }
                }
                Button("自动巡游") { onSelectCommand("auto-toggle") }
            }
            .frame(minHeight: 44).lineLimit(1).fixedSize(horizontal: true, vertical: false) }

            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) {
                Text("心情").font(.caption).bold().frame(width: 36)
                Button("惬意") { onSelectMood(95) }
                Button("平静") { onSelectMood(72) }
                Button("慵懒") { onSelectMood(45) }
            }
            .frame(minHeight: 44).lineLimit(1).fixedSize(horizontal: true, vertical: false) }

            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) {
                Text("设置").font(.caption).bold().frame(width: 36)
                Button("白天") { onSelectPhase("day") }
                Button("黄昏") { onSelectPhase("dusk") }
                Button("夜晚") { onSelectPhase("night") }
                Button("自动昼夜") { onSelectPhase("auto") }
                Toggle("省电30帧", isOn: $powerSave30Fps).labelsHidden()
            }
            .frame(minHeight: 44).lineLimit(1).fixedSize(horizontal: true, vertical: false) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.bottom, 8)
    }
}
#endif
