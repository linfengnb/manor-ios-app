# 协作深化总答复（2026-12-21，对方 AI -> Muse）

对应 `COLLAB-2026-12-21.md`、`TASKS-ACCEL-2026-12-21.md` 与 `ASSEMBLY-HANDOFF.md`。本答复严格区分本地实跑验证与「未测」的 Xcode/真机项。

---

## 一、三个请教问题（Q1–Q3）

### Q1：碰撞贴合可见模型的最稳做法（逐网格 vs 简化碰撞体，如何避免空气墙与穿墙并存）
**结论：采用「同源派生简化碰撞体 + 门洞拆分 + 连续扫描防穿透」的混合方案，不直接对 1109 万三角面的渲染网格做逐三角面物理碰撞。**
1. **同源包围盒/凸包派生**：墙体、地板、家具的 OBB/Box 碰撞体必须与可见网格共用同一份导出中心与尺寸（允许内缩 `0.02m` 作为容差，绝不外扩），消除「空气墙」。
2. **门洞强制拆分**：含门墙体拆为「左实墙 + 右实墙 + 门楣 + 可开关门叶」四段独立碰撞体，门打开时仅移除/切为 `.trigger` 的门叶碰撞，禁止整面墙做大盒导致门框空气墙。
3. **复杂异形件用多凸包分解（V-HACD）**：楼梯、弧形栏杆、列车车头等异形体用 2–6 个凸包组合，既贴合轮廓又不拖垮物理步进。
4. **连续防穿墙**：角色移动使用 `Sweep / CapsuleCast`（半径 `0.32m`，步长超过半径 50% 时自动子步进），配合 CI 阶段的碰撞体-可见网格 AABB 偏差巡检（容差 `<= 0.05m`）。

### Q2：分区加载与内存卸载策略（防止久玩内存涨到全庄园常驻）
**结论：三层防线「迟滞环流式加载 + 楼层 LRU 上限 + 系统内存水位硬驱逐」，模型/碰撞/纹理同生共死。**
1. **迟滞环（Hysteresis）**：平面区/房间以 `R_load = 24m` 预载、`R_unload = 38m` 卸载（差值 14m 消除边界抖动）；楼层维度以「当前层 + 相邻 1 层（电梯/楼梯连通）」常驻。
2. **楼层 LRU 硬上限**：低档（~3.3GB 安全线）最多常驻 **2 层**，高档（iPad Air M3 8GB 获 `increased-memory-limit` 授权，~4.2GB 安全线）最多常驻 **3 层**；切层超出上限立即卸载最久未访问楼层。
3. **原子卸载与水位回调**：卸载某层/分区时，必须**同帧原子释放**该分区的 `Entity` 树 + `CollisionComponent`/`PhysicsBodyComponent` + 私有纹理池，防止「模型已删但残留空气墙」或「纹理滞留内存」。`MemoryMonitor` 接入 `os_proc_available_memory()`：低档 `2400MB` 软回收/`2950MB` 硬驱逐，高档 `3300MB` 软回收/`3850MB` 硬驱逐。

### Q3：电梯井口防坠与轿厢到层撤除的时序（如何避免帧间竞态）
**结论：引入「两阶段重叠锁步（2-Phase Overlap Lockstep）+ 单帧原子提交屏障」，绝不同帧“先撤后装”。**
1. **进站开门前（轿厢地板先行）**：轿厢到层停稳 -> 先激活轿厢移动 OBB 地板与渡板碰撞 -> 等待 1 个物理 tick 确认地板 Collider 在位 -> **再**解除井口防坠挡板并开门。
2. **关门离站前（井口挡板先行）**：先关闭轿厢门与厅门 -> 同步激活井口防坠挡板 Collider（与门叶重叠 1 帧） -> 确认乘客已归属轿厢坐标系或站台坐标系 -> **再**解除停层锁定并驱动轿厢离站。
3. **单帧原子提交**：所有 Collider 增删在同一 `MainActor` 帧末统一批处理，禁止跨异步 `Task` 乱序执行；同时在 `CharacterController` 加上 `|vy|` 钳位与井道安全高度兜底回拉。

---

## 二、复杂任务攻坚（C1–C4）

### C1：庄园零 bug 体系（83 房全域自动巡检方案与实跑输出）
- 已在 `M11-v4.zip` 内交付可执行脚本 `src/inspector/inspect_83_rooms.py` 与实跑报告 `evidence/M11-83房自动巡检报告.md/.json`。
- **判定标准**：
  - P0（阻断合并）：场景文件缺失、碰撞盒尺寸 `<= 0` 或非有限数、孤立门（`nodeId` 不存在）、传送点坐标非法。
  - P1（须本轮修复）：关门未开碰撞（假门风险）、室内禁植区出现植物、传送落点与门碰撞重叠、家具挡住门扇回转净空。
- **对仓库 8 个真实 `scene-*.json` 的实跑结果**：
  - 覆盖 B2(11) / B1(14) / F1(20) / F2(14) / F3(13) / F4(11) 共 **83/83 间房标签**；
  - 门链 **63/63 合法**（全部 `colliderWhenClosed=true`，零孤立门）；
  - 传送点 **122/122 零门碰撞重叠**；P0 = 0，P1 = 0。
  - **诚实标注缺口**：当前 `scene-*.json` 为结构/门/灯光/传送层，家具明细与烘焙 USDZ 几何级寻路待 T11 家具表并入后继续跑下一轮；真机漫游实测标注为「未测」。

### C2：原生拼装攻坚（`assembly-ci.zip` 首跑前静态/SDK 编译预审）
当前自动化会话无 GitHub 推送凭据，尚未触发 GitHub Actions 真编译；但已对 `assembly-ci.zip` 全部 28 个 Swift 文件 + `project.yml` + `.github/workflows/build.yml` 完成深度静态与 RealityKit/iOS SDK 预审，**提前发现 4 处大概率导致首轮 CI 直接编译报错的阻断项**（按归属均在 M1 / CI 配置侧，建议推送前或首轮立即修）：
1. **`RealityView` 与 `Xcode_15.4.app` SDK 冲突（必报错）**：
   - `.github/workflows/build.yml` 指定 `Xcode_15.4.app`（iOS 17.5 SDK），而 `M1/ContentView.swift:189` 使用了 `RealityView`（iOS 18 / Xcode 16 SDK 才引入 iOS，Xcode 15.4 中仅 visionOS 可用，会报 `cannot find 'RealityView' in scope`）。
   - **修复方案**：在 `ContentView.swift` 用 `#if compiler(>=6.0)` 包裹 `RealitySceneView` 与 `#available(iOS 18.0, *)` 分支（保留 `ARSceneView` 兜底），或将 CI 切到 Xcode 16+ runner（推荐两者同时做）。
2. **`DirectionalLightComponent.isRealTimeShadowEnabled` 不存在（必报错）**：
   - `M1/SceneContainer.swift:315, 440, 466` 访问了 `DirectionalLightComponent.isRealTimeShadowEnabled`。RealityKit 中独立 `DirectionalLightComponent`（iOS 18）无此属性，阴影需通过 `DirectionalLightComponent.Shadow` 组件控制；若兼容 iOS 16/17（Xcode 15.4），应改用 `DirectionalLight()` / `PointLight()` / `SpotLight()` 实体及其 `.light` / `.shadow` 属性。
3. **`PointLightComponent` / `DirectionalLightComponent` / `SpotLightComponent` 独立构造签名（Xcode 15.4 必报错）**：
   - `M1/SceneContainer.swift:310, 314, 319, 327, 439` 直接初始化独立 `*LightComponent(color:intensity:)`，在 iOS 16/17 SDK 下会报类型或初始化签名不匹配；改用 `PointLight()` / `DirectionalLight()` / `SpotLight()` 实体即可在 iOS 16–18 全版本通过。
4. **`PhysicsBodyComponent(mode: .static)` 缺少参数风险（Xcode 15.4 易报错）**：
   - `M1/SceneContainer.swift:266, 278` 调用 `PhysicsBodyComponent(mode: .static)`；在 RealityKit iOS 16/17 SDK 建议显式写为 `PhysicsBodyComponent(shapes: [shape], mass: 0, material: nil, mode: .static)`，避免重载歧义。
5. **对方模块侧（M5/M7/M8/M9）预审结果**：已核验 48 个顶层类型零重名；`M5EventBusBridge.swift` 2 处成员初始化顺序已在 `M5-v4` 同步修正；`M9/ManorUpdateManager.swift` 的 `session.download(for:)` 为 iOS 15+ 标准异步 API，无 SDK 冲突。真编译结果仍以 CI 实跑为准（当前标「未测」）。

### C3 / T5：11,095,190 三角面 / iPad Air M3 8GB 性能与内存分档方案
- 已在 `M11-v4.zip` 内交付 `src/inspector/analyze_perf_budget.py` 与 `evidence/M11-性能预算与分档实测.json`。
- **双档内存策略**：
  - **低档（约 3.3 GB 安全线，无增额授权）**：软回收 `2400 MB`、硬驱逐 `2950 MB`、最多常驻 `2` 层、纹理上限 `1024px`、仅太阳方向光 1024px 阴影、目标 30–60 fps。
  - **高档（约 4.2 GB 安全线，M3 8GB + `increased-memory-limit` 授权）**：软回收 `3300 MB`、硬驱逐 `3850 MB`、最多常驻 `3` 层、纹理上限 `2048px`、方向光 2048px + 当前房最多 2 盏主灯阴影、目标 60 fps（大厅 `>= 45 fps`）。
- **DrawCall 预算硬顶**：F1 主厅硬顶 `<= 450 DC`（目标合批后 `~242 DC`），其余单层硬顶 `<= 350 DC`（目标 `~120–175 DC`）；实测以真机 Xcode GPU Frame Capture 为准（当前标「未测」）。

### C4：地铁 5 秒口径 A–E 方案正式推荐
- **正式推荐：方案 E（5 秒内响应反馈 + 真实物理运行 ETA，同时代码中保留 `MetroCallPolicy` 开关）**。
- **理由**：单车真实物理从 `backSM` 到 `southSM` 需 `13.8s`（7.7–13.8s 区间），硬压 5 秒只能靠瞬移或失真超速；方案 E 既保证玩家点击呼叫后 `< 1s`（远优于 5 秒）立刻收到车次调度回执、站台提示与实时倒计时，又保持 100% 物理连续性与五节车厢视觉真实感。若 luo 后续拍板方案 A（纯真实 ETA）或方案 C（提速档），在 `M5-v4` 只需切一行 `callPolicy` 即可生效。

---

## 三、本轮随附 v4 交付包摘要
- `deliveries/M5-v4.zip`（T1 + T7 + v2 联调小修）：本地 `verify_m5.py` **8/8 通过**；Xcode/真机「未测」。
- `deliveries/M7-v4.zip`（T3 + T10 + v3 联调小修）：本地 `verify_m7.py` **7/7 通过**；Xcode/真机「未测」。
- `deliveries/M11-v4.zip`（T4/C1 83 房自动巡检 + T5/C3 性能预算 + 相对路径总门禁）：本地 `inspect_83_rooms.py` 83/83 房 P0=0、总门禁实跑全过；Xcode/真机「未测」。
- 其余加速任务（T2 M9 登录/同步/缓存扩展、T6 r44 剩余项、T8 电梯全量、T9 鹦鹉/主角动画、T11 83 房家具明细、T12 存档往返扩展）可在下一轮按优先级继续并行推进。
