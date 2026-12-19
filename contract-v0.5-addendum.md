# 契约 v0.5 增补登记（2026-12-20，Muse 总协调）

依据 M5/M7/M9/M11-v1 复核（reviews/M5M7M9M11-v1-复核报告.md），v0.5 两项变更，自本登记起交付声明写「依据契约 v0.5」。

## 1. 事件命名统一
- 火车选站事件登记名统一为 `train.destinationSelected`（v0.3 登记名）。EventBus.swift 的 ManorEventName.trainSelectStation 原始值已由 `train.selectStation` 改为 `train.destinationSelected`；Swift API 名（publishTrainSelectStation / subscribeTrainSelectStation / TrainSelectStationPayload）保留不变，跨模块以登记名为准。

## 2. EventBus 补地铁三事件
新增（载荷与火车同构）：
- `metro.call` — MetroCallPayload(stationId, source)
- `metro.destinationSelected` — MetroDestinationSelectedPayload(stationId, destinationStationId)
- `metro.driveInput` — MetroDriveInputPayload(mode, throttle -1...1 推前进拉后退, brake 0...1, horn)
发布/订阅 API：publishMetroCall / subscribeMetroCall 等六个，与火车三事件同模式。M5-v2 须绑定 EventBus 消费 metro/train 六事件；M7 面板发布 metro 三事件。

## 3. 面板位置定版（luo 2026-12-20 00:44）
所有弹窗面板（选楼层/选站/驾驶/遥控器/选择项）放屏幕最上面弹出，顶部贴边，不压底部控制行、不弹中间。M7-v2 按此改（v1 的三行贴底作废）。

## 冻结状态
M2、M8、M7（逻辑层）、M9 冻结；M5、M11 退回小修出 v2（条目见复核报告）。四模块真机项维持未测，待 CI 首跑与真机联调。
