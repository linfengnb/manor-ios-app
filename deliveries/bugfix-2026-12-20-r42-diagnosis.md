# 庄园网页版第 42 轮真机 Bug 根因诊断与修复方案（对应 BUG-HELP-2026-12-20.md）

依据契约 v0.5（及第 42 轮定版口径）。说明：本方案基于 M5/M7 逻辑层、真实 M2 场景数据及 iOS Safari/WKWebView 内存机制给出可直接并入的修复代码与架构建议；**网页版真机构建与实走验证均为「未测」，须由 Muse 并入后在真机复测**。

## 1. M5 侧：火车停站自动开门失效与碰撞放行 + 摇杆方向反转

### 1.1 火车停站自动开门真机不生效的三大常见根因
1. **门网格与门段碰撞体分离**：门动画只改了门片 `mesh.position`，但车厢外墙仍挂着整块 BoxCollider（或静态合并碰撞体未按门洞切分），导致门视觉未开或门开了人仍被空气墙挡住。
2. **坐标/距离判定在世界坐标与轨道弧长 `s` 之间混用**：停站对位后用欧氏距离判断人物靠近车门时，若未把人物坐标投影到车厢局部坐标（或车头朝向 `headRight` 符号取反），会一直判定人物不在门区。
3. **帧循环状态覆盖**：每帧 `updateTrain(dt)` 在自动巡航分支无条件把 `doorProgress` 插值回 `0`，覆盖了停站事件触发的开门状态。

### 1.2 可直接并入的触发链与碰撞放行状态机（TypeScript）
```ts
export type TrainDoorPhase = 'closed' | 'opening' | 'open' | 'closing';

export interface DoorSegment {
  doorId: string;
  meshLeft: { position: { x: number; z: number } };
  meshRight: { position: { x: number; z: number } };
  colliderEnabled: boolean; // 与物理检测直接绑定，绝不走缓存副本
  openOffset: number;       // 单扇滑开距离，如 0.65m
  progress: number;         // 0 = 关, 1 = 开
}

export class TrainDoorChain {
  phase: TrainDoorPhase = 'closed';
  doors: DoorSegment[];

  constructor(doors: DoorSegment[]) {
    this.doors = doors;
  }

  // 停稳对位（speed === 0 && alignError <= 0.15m）后由状态机单入口触发
  onTrainAlignedStopped(): void {
    if (this.phase === 'closed' || this.phase === 'closing') {
      this.phase = 'opening';
    }
  }

  // 发车前或手动油门 |throttle| > 0.05 时调用：先关门恢复碰撞，门全关后才允许加速
  requestCloseBeforeDepart(): boolean {
    if (this.phase === 'closed') return true;
    this.phase = 'closing';
    return false;
  }

  tick(dt: number): void {
    const step = Math.min(dt, 0.1) * 1.6; // ~0.62s 完整开/关
    if (this.phase === 'opening') {
      let allOpen = true;
      for (const d of this.doors) {
        d.progress = Math.min(1, d.progress + step);
        d.meshLeft.position.z = -d.openOffset * d.progress;
        d.meshRight.position.z = d.openOffset * d.progress;
        // 门开度 > 75% 立刻放行碰撞，保证人物可直接走入车厢
        d.colliderEnabled = d.progress < 0.75;
        if (d.progress < 1) allOpen = false;
      }
      if (allOpen) this.phase = 'open';
    } else if (this.phase === 'closing') {
      let allClosed = true;
      for (const d of this.doors) {
        d.progress = Math.max(0, d.progress - step);
        d.meshLeft.position.z = -d.openOffset * d.progress;
        d.meshRight.position.z = d.openOffset * d.progress;
        // 只要开始关门（开度 < 65%）立即恢复碰撞防夹/防坠
        d.colliderEnabled = d.progress < 0.65;
        if (d.progress > 0) allClosed = false;
      }
      if (allClosed) this.phase = 'closed';
    }
  }
}
```
**关键回归锁**：物理检测函数 `checkPlayerCollision()` 必须跳过 `colliderEnabled === false` 的门段碰撞体；车厢外墙碰撞体必须拆成「车壁实段 + 门洞可开关段」，严禁一整块长方体包住整节车厢。

### 1.3 驾驶摇杆方向反转修复（推前进、拉后退）
根因是浏览器指针/触摸坐标 `clientY` **向下为正**，而摇杆语义是**向上推为前进（`throttle > 0`）**：
```ts
// dy = pointerClientY - centerClientY（上推为负，下拉为正）
const normalizedForward = clamp(-(dy / maxRadius), -1, 1); // 显式取负：推前 > 0，拉后 < 0
const throttle = Math.abs(normalizedForward) < 0.08 ? 0 : normalizedForward;
// 驾驶优先：只要手动推/拉摇杆，强制关闭自动挡，松手不自动恢复
if (Math.abs(throttle) > 0.02) {
  autoDriveEnabled = false;
}
// 推进方向与车头朝向向量 headForward 点乘一致，绝不二次取反
trainHeadS = wrapS(trainHeadS + throttle * maxSpeed * safeDt);
```

---

## 2. M7 侧：电梯呼叫按钮 + 靠近弹选楼层面板 + 三视角恢复 + 顶部贴边定版

### 2.1 电梯交互状态机（去外门 + 门边呼叫按钮 + 靠近弹面板）
- **模型清理**：删除每层井口的外层装饰门 mesh 与外框方块墙碰撞体；仅保留轿厢内门（随到达状态开关）及井口防坠栏（轿厢不在本层时仅在井口边缘保留隐形防坠栏，轿厢到位并开门后立刻禁用该层防坠栏）。
- **门边按钮 + 靠近弹出带迟滞（防边界闪烁）**：
```ts
export type ElevatorPanelState = 'hidden' | 'visible';

export function updateElevatorProximity(
  distToDoorMeters: number,
  current: ElevatorPanelState,
  isInsideCab: boolean
): ElevatorPanelState {
  // 进入 2.4m 或已在轿厢内即弹出；离开 3.4m 自动收起（1.0m 迟滞防抖）
  if (isInsideCab || distToDoorMeters <= 2.4) return 'visible';
  if (distToDoorMeters >= 3.4) return 'hidden';
  return current;
}
```
- **触发路径**：点击门边呼叫按钮 → 立即呼叫轿厢到当前楼层并直接置 `panelState = 'visible'`（无需等走到 2.4m 内）。

### 2.2 三视角按钮恢复（第一人称 / 第三人称 / 自由视角）与输入解耦
- 恢复底部指挥行三枚独立按钮：`第一人称`、`第三人称`、`自由视角`（避免单按钮循环切丢状态）。
- **解耦原则**：移动摇杆/WASD 只写 `moveIntent = { forward, right }`；相机控制器按当前 `cameraMode` 消费 `moveIntent`：
  - `firstPerson` / `thirdPerson`：驱动角色胶囊体水平移动，相机跟随角色朝向（第三人称加防穿墙射线回缩）。
  - `freeCamera`：直接沿相机局部前后左右移动相机，不锁死角色输入管线；切换回第一/第三人称时立刻把焦点归还角色胶囊体。

### 2.3 所有弹窗面板统一顶部贴边弹出（契约 v0.5 §3）
选楼层、选站、驾驶、遥控器、传送、选择项全部挂载到同一个顶部槽位容器，彻底消除弹中间或压底部控制行的问题：
```css
.manor-top-popup-slot {
  position: fixed;
  top: calc(env(safe-area-inset-top, 0px) + 8px);
  left: 50%;
  transform: translateX(-50%);
  max-width: min(94vw, 680px);
  max-height: 36vh;
  overflow-y: auto;
  z-index: 40; /* 高于画布，不与底部控制条重叠 */
  pointer-events: auto;
}
```

---

## 3. 性能侧：iPad Air M3 (8GB) 网页版进不去/闪退内存预算与靠近加载建议

### 3.1 iOS Safari / WKWebView 真实内存红线
尽管 iPad Air M3 物理内存为 8 GB，但 iOS 对单个 `WebContent` 进程的 Jetsam 强杀红线通常在 **~1.2–1.5 GB（含 GPU 纹理与 JS 堆）**，在多标签或后台驻留时会骤降到 **~650–800 MB**。全庄园基线约 1094 万三角面若首屏全量加载，会瞬间触发 GPU 缓冲 + 纹理分配峰值而被 Jetsam 杀进程（表现为「卡加载/白屏闪退」）。

### 3.2 推荐内存与资源硬预算（网页版平板档）
| 维度 | 建议硬上限 | 落地手段 |
| --- | --- | --- |
| 首屏出生点总常驻（JS + GPU） | `<= 220 MB` | 首屏仅加载出生点所在分区（F1 大厅及相邻门厅） |
| 漫游过程总常驻峰值 | `<= 480 MB` | 超出卸载半径立即 `geometry.dispose()` + `material.dispose()` + `texture.dispose()` |
| 单张纹理分辨率 | `<= 1024×1024`（非关键贴图 `512`） | 关闭不必要的高分辨率 mipmap / 阴影贴图降为 `1024`（iPad 档） |
| 纹理总显存 | `<= 160 MB` | 优先 KTX2/BasisU（ASTC 4×4/6×6），禁首屏解码大量 PNG |
| 单帧可见三角面 | `<= 45 万面` / `draw call <= 180` | 同材质静态构件合批 + 重复家具/灯具 `InstancedMesh` |

### 3.3 靠近加载分区半径与「模型/碰撞同生共死」防空气墙架构
- **迟滞半径**：`R_load = 24 m`（进入 24 m 内异步装载分区），`R_unload = 38 m`（离开 38 m 且滞留满 3 秒再卸载），14 m 迟滞带彻底避免玩家在门口来回走动导致反复加载卡顿。
- **同生共死硬约束**：每个分区封装为单一 `ZoneHandle { meshes, colliders, dispose() }`：
  - **装载顺序**：模型与该分区碰撞体同时注册进场景与物理世界。
  - **卸载顺序**：先从物理世界移除 `zone.colliders`，再 `dispose` `zone.meshes`——**严禁把全局静态碰撞体提前一次性注册而模型延迟加载**（这就是大厅空气墙反复出现的根本原因）。

---

## 4. 翼楼梯两跑间 0.6 m 缝隙封堵建议
- **根因**：双跑楼梯的休息平台（landing）宽度仅覆盖单跑或内侧扶手间距留出 `0.6 m` 净空，但平台板与楼板开口的 X/Z 边界未延伸到两跑内侧梁边。
- **自动审计与封堵公式**：对每组双跑楼梯取 `flightA.aabb` 与 `flightB.aabb`，计算两跑间内侧间隙 `gap = minX(rightFlight) - maxX(leftFlight)`；若 `gap > 0.05 m`，在休息平台标高 `landingY` 自动生成一块桥接底板（厚 `0.18 m`，宽 `gap + 0.12 m` 双边搭接防 Z-fighting）及两侧垂直栏板碰撞体（高 `1.1 m`），并在验收脚本中断言两跑内侧间隙在平台层处 `walkableGap == 0`。
