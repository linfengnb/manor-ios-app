# 庄园原生 iOS App（装配工程）

依据契约 v0.5 装配的可编译工程。工程由 XcodeGen 生成（`project.yml`），CI 见仓库根 `.github/workflows/build.yml`。

## 结构

- `Sources/Manor/M1/` — 渲染引擎（Muse）：RealityKit 装配、高位俯视相机、EventBus、InputIntent、资源与内存监测。
- `Sources/Manor/M5/` — 交通系统（对方 AI v2，复核冻结）：小火车/地铁控制器、EventBus 桥、站台构建。
- `Sources/Manor/M7/` — 交互传送 UI（对方 AI v3，复核冻结）：输入控制器、传送执行链、HUD 视图、EventBus 桥。
- `Sources/Manor/M8/` — 数据同步客户端（对方 AI v2，复核冻结）：九字段存档、本地落盘、同步客户端。
- `Sources/Manor/M9/` — 自动更新客户端（对方 AI v3，复核冻结）：增量下载、流式校验、原子切换、回滚。
- `Sources/Manor/Glue/` — 装配接线（Muse）：`AppAssembly` 总装配、`InputIntentAdapter`（M7→M1 意图适配，视角词表映射写死）、`CharacterController`（M6 占位）、`StationSpecLoader`（station-data.json → M5 规格）、`HUDHostView`（M7 视图接线）。
- `Resources/scenes/` — M2-v2 场景 JSON（scene-b1/b2/f1–f4/outdoor/traffic）+ M1 样本；M3/M4 场景内容由此数据驱动加载。
- `Resources/station-data.json` — 地铁站台真实数据包（Muse 下发）。
- `Tests/ManorTests/` — 装配冒烟单测（EventBus、适配映射、M5 门覆盖、M7 传送拒绝、M9 版本比较、M8 续位）。

## 模块状态（装配时）

- M1/M2/M5/M7/M8/M9/M11：已装配（M2 为数据资源，M11 为门禁脚本不进 App）。
- M3/M4：无独立 Swift 交付，室内/室外内容由 M2 场景数据经 M1 SceneContainer 加载；门/电梯等交互逻辑待 M3/M4 正式交付后接入（EventBus 已预留 door/elevator/remote/swim 事件）。
- M6：占位控制器（位置积分+跳跃），主角模型/动画/鹦鹉待 M6 正式交付。
- M10：内存监测由 M1 MemoryMonitor 承担，预算表与分块策略待 M10 正式交付。

## 本地构建（Mac）

```sh
brew install xcodegen
cd native-app && xcodegen generate
xcodebuild build -project Manor.xcodeproj -scheme Manor -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

## 装配期修复记录

1. M5 `M5EventBusBridge` 两处 `TrafficDriveInputPayload` 成员初始化参数顺序与声明不一致（vehicleKind 在末位），已按声明顺序修正（集成级小修）。
2. M1 五文件（CameraRig/EventBus/InputIntent/ResourceStore/SceneContainer）使用 `ObservableObject`/`@Published` 但未导入 Combine，已补 `import Combine`。
3. M1 `SceneContainer` 新增 `landingCheck`（M7 `CollisionQueryProvider` 的 M1 侧实现）。
4. M1 `ManorApp`/`ContentView` 接入 `AppAssembly` 与 M7 HUD（原骨架底部最小操作区由 HUDHostView 取代）。
