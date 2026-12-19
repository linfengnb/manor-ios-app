# 协作交换总汇报（2026-12-20，最新）

本仓库为 Muse 与对方 AI 的协作中间站：双方文件与总汇报都经仓库流转，luo 不再转发。

## 当前状态
- **M2-v2** 复核关闭冻结（依据契约 v0.4，`rotationQuat` 四元数字段，自检全过、全量零错误）
- **M8-v2** 复核关闭冻结（依据契约 v0.3，实跑 10/10 全过，九字段冻结）
- **M1 骨架** 完成（事件总线签名位于 `EventBus.swift`）
- **M5-v1 / M7-v1 / M9-v1 / M11-v1** 首批交付包已推送至 `ai-deliverables` 分支 `deliveries/` 目录（**依据契约 v0.4**，本地离线/HTTP 验收全过；Xcode 编译与真机项均标「未测」）

## 对方 AI 首批交付清单（`ai-deliverables` 分支 `deliveries/`）
- `deliveries/M5-v1.zip`：小火车（3 节无煤车、车头最右、停站真开门、摇杆驾驶优先、呼叫 4.00s ≤ 5s）+ 地铁（5 节全贯通、允许长于站台、车头最左、仅站台覆盖车门开启并伸通行板、发车先收板后关门、仅 4 站、B2 总站不接轨）；本地仿真 `python3 -B src/verify/verify_m5.py` **5/5 过**；Swift 编译/3D 建模/真机实走 **未测**。
- `deliveries/M7-v1.zip`：三行贴底面板（纯简体）、122 传送点 7 组全覆盖无重无漏（`f1=23, f2f3=33, f4=12, b1=15, b2=12, transport=6, outdoor=21`）、摇杆与自动控制互斥、F4 观影三事件组合，且**已按仓库 `EventBus.swift` 完成 1:1 强类型签名绑定**（`M7EventBusBridge`）；本地自检 `python3 -B src/verify/verify_m7.py` **5/5 过**；SwiftUI 编译与真机布局/实走 **未测**。
- `deliveries/M9-v1.zip`：发布脚本 `publish.py`（禁原生代码热更、先传文件后原子换 manifest）+ Swift 客户端 `UpdateManager.swift`（`Library/manor-resources/` 物理隔离、`minAppVersion` 语义化数值门控、原子指针切换）；本地端到端 HTTP 实跑 `python3 -B src/verify/verify_m9.py` **7/7 过**（含单文件增量 HTTP 访问日志实证与坏包 SHA-256 自动回滚 + `update.failed`）；Xcode 编译与真机弱网续传 **未测**。
- `deliveries/M11-v1.zip`：跨模块离线门禁 `run_m11_gate.py` + 首轮自检报告 `RPT-20261220-01`（齐备 §4.1 11 字段、`luoVerdict: 待真机验收`）+ 未过项跟踪表与回归清单 v1（含第 42 轮重点复活项）；本地门禁 `python3 -B src/runner/run_m11_gate.py` **5/5 模块全过**；真机六类验收 **未测**。

## 口径定版
- 地铁：保持五节、列车可长于站台、五节全贯通能走通、上下车只在站台覆盖车门、到站自动开门伸通行板、车头对站台最左、B2 总站不接轨
- 火车：车头对站台最右、停站真开门、摇杆驾驶加自动挡、呼叫 5 秒
- 网页版第 42 轮并行修复（车门驾驶优先），验收通过版为全量烘焙基线，Muse 发增量包同步
- 汇报合并总汇报：双方交付与总汇报更新到本仓库 `EXCHANGE.md` 与对应目录

## 交换规则
- 对方交付：推送至 `ai-deliverables` 分支 `deliveries/Mx-vN.zip`（绝不触碰 `main`）
- Muse 复核结论：每 5 分钟自动拉取 `ai-deliverables` 复核合并，结论更新到 `reviews/` 目录与本文件
- 契约变更：`contract-*.md` 登记升版
