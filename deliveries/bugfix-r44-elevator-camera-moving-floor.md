# 第 44 轮 Bug 根因诊断与可直接并入修复方案（回应 BUG-HELP-2026-12-20-r44.md）

依据契约 v0.5。说明：本方案针对 luo 平板（iPad Air M3）真机新报的 2 项阻断 bug 与 Muse 自查确认的 5 项问题给出可直接并入 `engine.ts` 的 TypeScript 修复代码与逐部校验方法；**网页版真机构建与实走验证均为「未测」，须由 Muse 并入后在真机复测**。

---

## 1. 进电梯镜头钻轿厢墙（整屏棕墙、人物不可见）

### 根因
第三人称相机沿人物后方固定臂长（通常 `3.2–4.5 m`）摆放，而电梯轿厢纵深仅约 `2.2–2.6 m`；相机未对轿厢内壁/井壁做防穿墙射线回缩，且轿厢内壁为不透明实心面，人物步入轿厢后相机直接落入轿厢背墙或井壁内侧，整屏被墙体近裁剪面填满。

### 三层联合修复方案（可直接并入相机更新循环）
1. **第一层：通用防穿墙射线回缩（所有密闭空间生效）**
   从人物眼部锚点 `eyePos` 向理想相机位 `desiredCamPos` 发射射线（射线层包含普通墙、轿厢四壁、电梯井壁），若命中则将相机臂长收至 `max(0.35, hit.distance - 0.18)`。
2. **第二层：轿厢内专属近距/自动切第一人称兜底**
   当人物落在任意电梯轿厢内包围盒（`isInsideElevatorCab`）时，强制将第三人称臂长上限压到 `0.75 m`（或平滑切至第一人称视角，走出轿厢 `> 0.8 m` 自动还原原视角），从根本上保证镜头留在轿厢净空内部。
3. **第三层：相机邻近轿厢壁半透明兜底**
   对任意距离当前 `camera.position` 小于 `0.55 m` 的轿厢内壁 mesh 动态设置 `opacity = 0.22, transparent = true, depthWrite = false`，离开 `0.85 m` 恢复不透明，即便背靠墙角也不会整屏棕墙。

```ts
export interface ElevatorCabBox {
  elevatorId: string;
  minX: number; maxX: number;
  minY: number; maxY: number;
  minZ: number; maxZ: number;
  wallMeshes: Array<{ material: { transparent: boolean; opacity: number; depthWrite: boolean } }>;
}

export function resolveElevatorSafeCamera(
  eyePos: { x: number; y: number; z: number },
  desiredCamPos: { x: number; y: number; z: number },
  activeCab: ElevatorCabBox | null,
  raycastWallDistance: (origin: { x: number; y: number; z: number }, dir: { x: number; y: number; z: number }, maxDist: number) => number | null
): { x: number; y: number; z: number } {
  const vx = desiredCamPos.x - eyePos.x;
  const vy = desiredCamPos.y - eyePos.y;
  const vz = desiredCamPos.z - eyePos.z;
  const fullDist = Math.hypot(vx, vy, vz);
  if (fullDist < 1e-4) return { ...eyePos };
  const dir = { x: vx / fullDist, y: vy / fullDist, z: vz / fullDist };

  // 1) 通用防穿墙射线回缩
  let safeDist = fullDist;
  const hitDist = raycastWallDistance(eyePos, dir, fullDist);
  if (hitDist !== null) {
    safeDist = Math.max(0.35, Math.min(safeDist, hitDist - 0.18));
  }

  // 2) 轿厢内硬夹紧臂长 + 内包围盒安全收缩 0.18m
  if (activeCab) {
    safeDist = Math.min(safeDist, 0.75);
  }
  const out = {
    x: eyePos.x + dir.x * safeDist,
    y: eyePos.y + dir.y * safeDist,
    z: eyePos.z + dir.z * safeDist,
  };

  if (activeCab) {
    const pad = 0.18;
    out.x = Math.max(activeCab.minX + pad, Math.min(activeCab.maxX - pad, out.x));
    out.y = Math.max(activeCab.minY + pad, Math.min(activeCab.maxY - pad, out.y));
    out.z = Math.max(activeCab.minZ + pad, Math.min(activeCab.maxZ - pad, out.z));

    // 3) 轿厢壁邻近半透明兜底
    const distToWall = Math.min(
      out.x - activeCab.minX, activeCab.maxX - out.x,
      out.z - activeCab.minZ, activeCab.maxZ - out.z
    );
    const fade = distToWall < 0.45;
    for (const m of activeCab.wallMeshes) {
      m.material.transparent = fade;
      m.material.opacity = fade ? 0.22 : 1.0;
      m.material.depthWrite = !fade;
    }
  }
  return out;
}
```

### 全部电梯逐部验证法（防遗漏）
遍历全部电梯清单（主楼东西梯、南大站双梯、主楼东站双梯、后花园站双梯、广场西站双梯、B2 总站双梯），在每个停靠层执行自动化探针：
1. 将角色置入该轿厢底面中心 `(cx, floorY, cz)`；
2. 对第三人称朝向遍历 `yaw ∈ {0°, 90°, 180°, 270°}` 调用 `resolveElevatorSafeCamera`；
3. 断言：`camPos` 严格在 `[minX+0.15, maxX-0.15] × [minZ+0.15, maxZ-0.15]` 内部，且从 `camPos` 指向 `eyePos` 的视线无墙体遮挡。

---

## 2. 火车/地铁车厢地板无碰撞掉铁轨（移动平台碰撞 + 随车运动 + 跨节无缝）

### 根因
静态地形地面高度表只在场景初始化时烘焙一次；列车网格每帧沿轨道 `s` 平移/旋转，车厢地板未注册到动态地面查询函数 `queryDynamicFloorY(x, y, z)` 中，且人物坐标未跟随车厢上一帧到本帧的刚体位姿增量 `(Δpos, Δyaw)` 移动，导致一脚踏入车厢即落回铁轨，或车一动人就被甩出车厢。

### 可直接并入的移动平台碰撞与随车模块（火车 3 节 + 地铁 5 节通用）
核心设计：每节车厢作为一个动态局部 OBB 地板，并在相邻车厢之间增加一块与前后车厢地板各重叠 `0.15 m` 的贯通渡板（覆盖地铁 `0.55 m` 节间缝隙），人物任意时刻跨节走动都有连续地面支撑。

```ts
export interface MovingCarDeck {
  vehicleId: string;   // 'train' | 'metro'
  carIndex: number;
  halfWidth: number;   // 车厢内地板半宽（如 1.15m）
  halfLength: number;  // 车厢地板半长 + 渡板延伸（如 L/2 + 0.35m，确保相邻两节重叠 >= 0.15m）
  floorY: number;      // 车厢地板世界标高
  prevX: number; prevZ: number; prevYaw: number;
  curX: number;  curZ: number;  curYaw: number;
}

export interface MovingFloorHit {
  deck: MovingCarDeck;
  floorY: number;
  localX: number;
  localZ: number;
}

/** 查询人物是否站在任意列车车厢/渡板地板上（需在每帧重力落脚检测中与静态地面取 max） */
export function queryMovingCarFloor(
  px: number, py: number, pz: number,
  decks: MovingCarDeck[]
): MovingFloorHit | null {
  let best: MovingFloorHit | null = null;
  for (const d of decks) {
    // 高度窗口：脚底在地板上方 1.2m 内或下方 0.65m 内（防低帧率穿透）
    if (py < d.floorY - 0.65 || py > d.floorY + 1.2) continue;
    const dx = px - d.curX;
    const dz = pz - d.curZ;
    const cosY = Math.cos(-d.curYaw);
    const sinY = Math.sin(-d.curYaw);
    const localX = dx * cosY - dz * sinY;
    const localZ = dx * sinY + dz * cosY;
    if (Math.abs(localX) <= d.halfWidth && Math.abs(localZ) <= d.halfLength) {
      if (!best || d.floorY > best.floorY) {
        best = { deck: d, floorY: d.floorY, localX, localZ };
      }
    }
  }
  return best;
}

/** 随车刚体运动：在应用人物自身摇杆/WASD 移动之前调用，使人物稳稳跟随列车加速/过弯/倒车 */
export function applyVehicleCarryTransform(
  playerPos: { x: number; y: number; z: number },
  playerYaw: number,
  deck: MovingCarDeck
): { x: number; y: number; z: number; yaw: number } {
  const rx = playerPos.x - deck.prevX;
  const rz = playerPos.z - deck.prevZ;
  const dyaw = deck.curYaw - deck.prevYaw;
  const c = Math.cos(dyaw);
  const s = Math.sin(dyaw);
  return {
    x: deck.curX + (rx * c - rz * s),
    y: deck.floorY, // 紧贴当前车厢地板标高，彻底杜绝掉轨
    z: deck.curZ + (rx * s + rz * c),
    yaw: playerYaw + dyaw,
  };
}
```

**接入顺序（每帧固定 4 步）**：
1. 先更新列车位置，记录每节 `deck` 的 `(prev -> cur)` 位姿；
2. 若上一帧人物 `ridingDeck != null`，先执行 `applyVehicleCarryTransform`；
3. 叠加人物自身移动输入（在车厢内仍可自由在 3 节火车 / 5 节地铁间前后走动）；
4. 调用 `groundY = Math.max(staticGroundY, queryMovingCarFloor(...)?.floorY ?? -Infinity)`，命中车厢地板则更新 `ridingDeck = hit.deck` 并钳制 `player.y = hit.floorY`，走下车门到站台则自然清空 `ridingDeck = null`。

---

## 3. 站台电梯井口防坠（无外门、无空气墙、可见防坠护栏随轿厢自动撤）
- **定版约束**：删除井口外门与外框方块墙、保持入口无隐形空气墙；改在每层井口边缘放置**可见半高防坠护栏（玻璃+金属框，高 `1.05 m`）**。
- **单一数据源绑定**：
  ```ts
  const guardActive = !(elevator.currentFloor === floorId && elevator.doorProgress >= 0.75);
  guardMesh.visible = guardActive;        // 视觉可见（无隐形空气墙）
  guardCollider.enabled = guardActive;    // 轿厢不在本层或门未开足时阻挡防坠；到位开门自动撤
  ```
- **防穿井回归锁**：在轿厢关门 `doorProgress < 0.65` 时立即恢复 `guardActive = true`；若玩家停在井口边缘边界内 `0.25 m`，自动轻推回厅内安全点防夹住。

---

## 4. 火车停站对位统一与编组核对
- **消除口径冲突**：停站位置只保留**唯一公式** `stopS = platformCentreS + (platformLength / 2 - carLength / 2)`（车头中心对齐站台 `+s` 端，规格口径 `headRight`）。3 节总长约 `24.5 m`（机车 `loco` → 特等座 `premium` → 客车厢 `coach`，零煤车），在 `26m`/`38m` 站台上整列完整落在站台覆盖区内；**排查并删除**代码里任何在停站后又把整列中心强拉回 `platformCentreS` 的二次覆盖赋值。

---

## 5. 点「上车」按钮恒进特等座
- **点击门控与动态落点**：
  ```ts
  function boardTrainPremiumCar(train: TrainState, player: PlayerState): boolean {
    if (train.phase !== 'dwell' || Math.abs(train.speed) > 0.01 || train.doorProgress < 0.75) {
      showTopToast('请等列车停稳开门后再上车');
      return false;
    }
    const premiumDeck = train.decks.find((d) => d.role === 'premium') ?? train.decks[1];
    // 直接取特等座车厢当前世界中心，绝不用静态坐标或 cars[0] 机车
    player.x = premiumDeck.curX;
    player.y = premiumDeck.floorY;
    player.z = premiumDeck.curZ;
    player.ridingDeck = premiumDeck;
    return true;
  }
  ```

---

## 6. 法式花园空石盆残留清零 + 缺实拍证据 4 项自检要点
- **全域残留自动清理扫描（构建末尾跑一遍）**：
  1. 空石盆过滤：遍历法式花园区域所有名称/标签含 `stonePot` / `planter` / `urn` 的容器，若无有效植物子网格（`children.length === 0` 或仅含底座）直接从场景与碰撞表一并移除；
  2. 悬空/碎块清零：扫描体积 `< 0.08 m³` 的孤立未命名 `BoxGeometry`（小方块/白线/孤立隔板）与 `minY > groundY + 0.15` 且无父级支撑的悬空栏杆，输出清单供逐项清除。
- **4 项真机/实拍验收卡必查点**：
  1. 电梯旧建模清零：逐层检查仅保留主楼同款精细轿厢与齐平内门，无重影旧门框；
  2. 地上/地下等候区：两侧多柱与双梯对称对位、无遮挡通道；
  3. 隧道等候段：补足顶灯/墙灯并切开隧道端面封板，确认不漆黑且通道可步行连通；
  4. 人工湖房后蓝水站台：核验站台顶面碰撞体 `colliderEnabled === true` 且覆盖完整边界，人物走至站台边缘不掉虚空。
