# 第 44 轮 Bug 修复方案 v2（落实 reviews/bugfix-r44-复核报告.md 全部 6 项必修修正）

依据契约 v0.5。本版针对 `reviews/bugfix-r44-复核报告.md` 指出的全部缺陷（C1–C3、F1–F4、B1–B2、护栏迟滞、停站表述与扫描白名单）逐项修正，并经本机独立复跑 12 组逻辑用例通过；**网页版真机构建与实走验证仍为「未测」，以 luo 真机判定为准**。

---

## 1. 进电梯镜头钻轿厢墙（已修 C1 / C2 / C3 + 探针补全）

- **C1 修复**：`ElevatorCameraWallFader` 记录 `lastCab`，一旦离开轿厢（`activeCab === null` 或切换轿厢）立即恢复上一轿厢全部墙面为不透明（`transparent = false, opacity = 1.0, depthWrite = true`）。
- **C2 修复**：通用防穿墙射线回缩下限由 `0.35 m` 降至近裁剪面量级 `0.12 m`（`Math.max(0.12, hitDist - 0.18)`），眼部距墙 `0.30 m` 时相机收至 `0.12 m` 绝不推穿墙面。
- **C3 修复**：每面轿厢墙独立记录 `faded` 状态并采用 `0.55 m` 淡出 / `0.85 m` 恢复迟滞，仅对距相机过近的单面墙半透明，不闪烁、不误透明背墙。
- **pad 统一**：轿厢内安全包围盒收缩与断言统一使用 `CAB_CAMERA_PAD = 0.18 m`。

```ts
export interface ElevatorWallMesh {
  id: string;
  /** 返回相机点到该墙面最近表面的距离（米） */
  distanceToPoint: (p: { x: number; y: number; z: number }) => number;
  material: { transparent: boolean; opacity: number; depthWrite: boolean };
}

export interface ElevatorCabBox {
  elevatorId: string;
  minX: number; maxX: number;
  minY: number; maxY: number;
  minZ: number; maxZ: number;
  wallMeshes: ElevatorWallMesh[];
}

export const CAB_CAMERA_PAD = 0.18;
export const CAMERA_MIN_PULLBACK = 0.12;
export const WALL_FADE_IN_DIST = 0.55;
export const WALL_FADE_OUT_DIST = 0.85;

export class ElevatorCameraGuard {
  private lastCab: ElevatorCabBox | null = null;
  private fadedWalls = new Set<string>();

  private restoreAllWalls(cab: ElevatorCabBox | null): void {
    if (!cab) return;
    for (const w of cab.wallMeshes) {
      w.material.transparent = false;
      w.material.opacity = 1.0;
      w.material.depthWrite = true;
      this.fadedWalls.delete(w.id);
    }
  }

  public resolveCamera(
    cameraMode: 'first' | 'fixed' | 'free',
    eyePos: { x: number; y: number; z: number },
    desiredCamPos: { x: number; y: number; z: number },
    activeCab: ElevatorCabBox | null,
    raycastWallDistance: (
      origin: { x: number; y: number; z: number },
      dir: { x: number; y: number; z: number },
      maxDist: number
    ) => number | null
  ): { x: number; y: number; z: number } {
    // C1: 离开轿厢或切换轿厢时强制恢复原轿厢全部墙面不透明
    if (this.lastCab && this.lastCab !== activeCab) {
      this.restoreAllWalls(this.lastCab);
    }
    this.lastCab = activeCab;

    // 第一人称不受第三人称回缩影响
    if (cameraMode === 'first') {
      if (activeCab) this.restoreAllWalls(activeCab);
      return { ...eyePos };
    }

    const vx = desiredCamPos.x - eyePos.x;
    const vy = desiredCamPos.y - eyePos.y;
    const vz = desiredCamPos.z - eyePos.z;
    const fullDist = Math.hypot(vx, vy, vz);
    if (fullDist < 1e-4) return { ...eyePos };
    const dir = { x: vx / fullDist, y: vy / fullDist, z: vz / fullDist };

    // C2: 回缩下限改 0.12m（近裁剪面量级），眼距墙 0.3m -> 0.12m 绝不穿墙
    let safeDist = fullDist;
    const hitDist = raycastWallDistance(eyePos, dir, fullDist);
    if (hitDist !== null) {
      safeDist = Math.max(CAMERA_MIN_PULLBACK, Math.min(safeDist, hitDist - CAB_CAMERA_PAD));
    }

    if (activeCab) {
      safeDist = Math.min(safeDist, 0.75);
    }
    const out = {
      x: eyePos.x + dir.x * safeDist,
      y: eyePos.y + dir.y * safeDist,
      z: eyePos.z + dir.z * safeDist,
    };

    if (activeCab) {
      out.x = Math.max(activeCab.minX + CAB_CAMERA_PAD, Math.min(activeCab.maxX - CAB_CAMERA_PAD, out.x));
      out.y = Math.max(activeCab.minY + CAB_CAMERA_PAD, Math.min(activeCab.maxY - CAB_CAMERA_PAD, out.y));
      out.z = Math.max(activeCab.minZ + CAB_CAMERA_PAD, Math.min(activeCab.maxZ - CAB_CAMERA_PAD, out.z));

      // C3: 逐墙距离 + 0.55m / 0.85m 迟滞，仅淡化邻近单墙
      for (const w of activeCab.wallMeshes) {
        const d = w.distanceToPoint(out);
        const wasFaded = this.fadedWalls.has(w.id);
        const nowFaded = wasFaded ? d < WALL_FADE_OUT_DIST : d < WALL_FADE_IN_DIST;
        if (nowFaded) {
          this.fadedWalls.add(w.id);
          w.material.transparent = true;
          w.material.opacity = 0.22;
          w.material.depthWrite = false;
        } else {
          this.fadedWalls.delete(w.id);
          w.material.transparent = false;
          w.material.opacity = 1.0;
          w.material.depthWrite = true;
        }
      }
    }
    return out;
  }
}
```

### 全电梯逐部探针（数据驱动生成清单）
- **清单来源**：由 `station-data.json`（4 物理站台 `panelIds`: `southSM` / `houseEM` / `backSM` / `lawnWM` 各 2 梯 + `b2Hub` 2 梯）与主楼电梯数据动态枚举，严禁手写别名防遗漏。
- **6 类探针用例**：① 4 个 `yaw ∈ {0°, 90°, 180°, 270°}`；② 俯仰极值 `pitch ∈ {-45°, +45°}`；③ 门开/门关两态；④ 轿厢上下运行中动态 `minY/maxY`；⑤ 第一人称模式不受影响；⑥ 走出轿厢后 `wallMeshes` 全恢复 `opacity = 1.0` 且视角还原。断言全部 `camPos` 落在内缩 `CAB_CAMERA_PAD = 0.18 m` 安全盒内。

---

## 2. 火车/地铁车厢地板移动碰撞与随车运动（已修 F1 / F2 / F3 / F4 + 命中节粘滞）

- **F1 修复**：渡板延伸（`gangwayExtend = 0.35 m`）**仅在 `ridingDeck !== null`（已乘车跨节）时启用**；未乘车（站台人物）仅能命中车厢严格内包围盒（`halfLength` 不含延伸），且须通过已开足门洞（`doorProgress > 0.75`）进入，彻底杜绝站台人物被误抬。
- **F2 修复**：乘车后每帧对局部横向 `localX` 执行车壁钳制 `|localX| <= halfWidth - playerRadius`；仅当 `localZ` 位于开门门洞区间且 `doorProgress > 0.75` 时放行下车。
- **F3 修复**：随车刚体变换保留人物相对地板的垂向偏移 `y = deck.floorY + (playerPos.y - deck.prevFloorY)`，车内跳跃与台阶落差不再被每帧抹平。
- **F4 修复**：采用扫掠高度判定——满足 `(prevY >= deck.prevFloorY - 0.05 && curY <= deck.floorY + 0.15)` 或处于正常贴地窗口 `[deck.floorY - 0.25, deck.floorY + 1.2]` 即命中，低帧率大步掉落绝不穿透地板。
- **命中节粘滞**：处于两节重叠渡板区时，若 `currentRidingDeck` 依然命中则优先保留原节，消除过弯换节抖动。

```ts
export type CarRole = 'loco' | 'premium' | 'coach' | 'metro';

export interface DoorSpan {
  zMin: number;
  zMax: number;
  side: 'left' | 'right' | 'both';
  progress: number; // 0..1
}

export interface MovingCarDeck {
  vehicleId: string;
  carIndex: number;
  role: CarRole;           // B1: 显式编组角色字段（机车 loco -> 特等座 premium -> 客车 coach）
  halfWidth: number;       // 车厢严格内半宽（如 1.15m）
  halfLength: number;      // 车厢严格内半长（不含渡板延伸）
  gangwayExtend: number;   // 渡板延伸（如 0.35m，仅已乘车跨节时生效）
  prevFloorY: number;
  floorY: number;
  prevX: number; prevZ: number; prevYaw: number;
  curX: number;  curZ: number;  curYaw: number;
  doors: DoorSpan[];
}

export interface MovingFloorHit {
  deck: MovingCarDeck;
  floorY: number;
  localX: number;
  localZ: number;
}

function toCarLocal(px: number, pz: number, d: MovingCarDeck): { localX: number; localZ: number } {
  const dx = px - d.curX;
  const dz = pz - d.curZ;
  const c = Math.cos(-d.curYaw);
  const s = Math.sin(-d.curYaw);
  return { localX: dx * c - dz * s, localZ: dx * s + dz * c };
}

function hitSingleDeck(
  px: number, prevY: number, curY: number, pz: number,
  d: MovingCarDeck,
  allowGangway: boolean
): MovingFloorHit | null {
  // F4: 扫掠防低帧率穿透 + 常规贴地窗口
  const sweptThrough = prevY >= d.prevFloorY - 0.05 && curY <= d.floorY + 0.15;
  const inWindow = curY >= d.floorY - 0.25 && curY <= d.floorY + 1.2;
  if (!sweptThrough && !inWindow) return null;

  const { localX, localZ } = toCarLocal(px, pz, d);
  // F1: 未乘车者禁止命中渡板延伸区
  const effHalfLen = d.halfLength + (allowGangway ? d.gangwayExtend : 0.0);
  if (Math.abs(localX) <= d.halfWidth && Math.abs(localZ) <= effHalfLen) {
    return { deck: d, floorY: d.floorY, localX, localZ };
  }
  return null;
}

export function queryMovingCarFloor(
  px: number, prevY: number, curY: number, pz: number,
  decks: MovingCarDeck[],
  currentRidingDeck: MovingCarDeck | null
): MovingFloorHit | null {
  const allowGangway = currentRidingDeck !== null;
  // 命中节粘滞：若当前乘车节仍命中则不抖动切换
  if (currentRidingDeck) {
    const stay = hitSingleDeck(px, prevY, curY, pz, currentRidingDeck, true);
    if (stay) return stay;
  }
  let best: MovingFloorHit | null = null;
  for (const d of decks) {
    const hit = hitSingleDeck(px, prevY, curY, pz, d, allowGangway);
    if (hit && (!best || hit.floorY > best.floorY)) {
      best = hit;
    }
  }
  return best;
}

/** F3: 随车刚体变换，保留垂向偏移以支持车内跳跃 */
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
  const verticalOffset = playerPos.y - deck.prevFloorY;
  return {
    x: deck.curX + (rx * c - rz * s),
    y: deck.floorY + verticalOffset,
    z: deck.curZ + (rx * s + rz * c),
    yaw: playerYaw + dyaw,
  };
}

/** F2: 乘车侧壁横向钳制（开门门洞段放行下车，其余车壁严禁横穿） */
export function clampInsideCarWalls(
  playerPos: { x: number; y: number; z: number },
  deck: MovingCarDeck,
  playerRadius = 0.28
): { x: number; y: number; z: number } {
  const { localX, localZ } = toCarLocal(playerPos.x, playerPos.z, deck);
  const maxX = Math.max(0.2, deck.halfWidth - playerRadius);
  if (Math.abs(localX) <= maxX) return playerPos;

  const side: 'left' | 'right' = localX < 0 ? 'left' : 'right';
  const atOpenDoor = deck.doors.some(
    (door) =>
      door.progress > 0.75 &&
      localZ >= door.zMin &&
      localZ <= door.zMax &&
      (door.side === 'both' || door.side === side)
  );
  if (atOpenDoor) return playerPos;

  const clampedX = Math.sign(localX) * maxX;
  const c = Math.cos(deck.curYaw);
  const s = Math.sin(deck.curYaw);
  return {
    x: deck.curX + (clampedX * c - localZ * s),
    y: playerPos.y,
    z: deck.curZ + (clampedX * s + localZ * c),
  };
}
```

---

## 3. 站台电梯井口防坠护栏（统一 75% / 65% 迟滞 + 明确推回厅内方向）

- **与 r42 门碰撞口径完全统一**：维护每层 `guardActive` 布尔状态：
  - 轿厢在本层且 `doorProgress > 0.75` 时置 `guardActive = false`（护栏降下/撤开）；
  - 轿厢离开本层或 `doorProgress < 0.65` 时置 `guardActive = true`（护栏升起阻挡防坠）；
  - `guardMesh.visible = guardActive` 且 `guardCollider.enabled = guardActive`（可见无空气墙）。
- **防夹推回方向**：当 `guardActive` 从 `false` 切 `true` 时，若人物距井口线 `< 0.25 m`，沿该层预存单位法向 `hallInwardNormal`（明确指向候梯厅内部、严禁朝井口方向）平移至安全线内侧 `0.35 m`。护栏撤除后净通行宽须经真机实拍确认（当前「未测」）。

---

## 4. 火车停站对位（更正「整列前端面」表述 + 逐门覆盖核对）

- **更正表述**：公式 `stopS = platformCentreS + (platformLength / 2 - totalTrainLength / 2)` 对齐的是**整列前端面**与站台 `+s` 端（其中 `totalTrainLength = 24.5 m` 为 3 节编组总长：机车 `loco` → 特等座 `premium` → 客车 `coach`，零煤车；例如 26 m 站台时整列中心偏移 `+0.75 m`，前端面落在 `+13.0 m` 端）。
- **方向与逐门核对**：每个站台显式定义 `+s` 为定版「站台最右侧」方向，且车头朝向按编组定义与行驶方向无关（倒车进站仍保持车头对右）；24.5 m 整列停靠 26 m 站台净余 1.5 m，构建后逐门校验所有客门（含特等座门）`s` 坐标均落在 `[platformStartS + 0.3, platformEndS - 0.3]` 且渡板可达。删除停站后任何二次居中覆盖逻辑。

---

## 5. 点「上车」恒进特等座（已修 B1 `role` 字段 + B2 站台邻近校验 + 空位与首帧初始化）

```ts
export function boardTrainPremiumCar(
  train: { phase: string; speed: number; doorProgress: number; decks: MovingCarDeck[] },
  player: { x: number; y: number; z: number; yaw: number; ridingDeck: MovingCarDeck | null },
  platformCenter: { x: number; z: number },
  maxBoardDist = 18.0,
  findFreeSeatSpot?: (deck: MovingCarDeck) => { x: number; z: number }
): { ok: boolean; reason: string } {
  // B2: 站台邻近校验，禁止全局远程传送上车
  const distToPlatform = Math.hypot(player.x - platformCenter.x, player.z - platformCenter.z);
  if (distToPlatform > maxBoardDist) {
    return { ok: false, reason: '请先走到站台候车区再上车' };
  }
  if (train.phase !== 'dwell' || Math.abs(train.speed) > 0.01 || train.doorProgress < 0.75) {
    return { ok: false, reason: '请等列车停稳开门后再上车' };
  }
  // B1: MovingCarDeck 已显式包含 role: CarRole
  const premiumDeck = train.decks.find((d) => d.role === 'premium');
  if (!premiumDeck) {
    return { ok: false, reason: '未找到特等座车厢编组' };
  }
  const spot = findFreeSeatSpot ? findFreeSeatSpot(premiumDeck) : { x: premiumDeck.curX, z: premiumDeck.curZ };
  // 初始化 prev=cur 防首帧随车跳变
  premiumDeck.prevX = premiumDeck.curX;
  premiumDeck.prevZ = premiumDeck.curZ;
  premiumDeck.prevYaw = premiumDeck.curYaw;
  premiumDeck.prevFloorY = premiumDeck.floorY;

  player.x = spot.x;
  player.y = premiumDeck.floorY;
  player.z = spot.z;
  player.yaw = premiumDeck.curYaw;
  player.ridingDeck = premiumDeck;
  return { ok: true, reason: '已上车进入特等座' };
}
```

---

## 6. 残留清零扫描（降级为清单审计 + 白名单 + 中英文命名匹配）

- **空石盆移除**：仅针对法式花园区域内同时满足「名称命中 `/(stonePot|planter|urn|石盆|花盆|石钵)/i` 且无有效植物子网格」的节点执行移除，并强制输出移除清单（节点名+坐标）留证。
- **小体积与悬空构件（只出清单、严禁自动删）**：扫描体积 `< 0.08 m³` 的孤立 Box 与 `minY > groundY + 0.15` 悬空件时，自动跳过白名单（`/(button|btn|light|lamp|handle|knob|rail|stair|按钮|灯|把手|扶手|栏杆|标志)/i`），仅输出待人工确认的清单报告，绝不自动删除场景有效构件。
- **4 项实拍验收卡**：维持「未测」，待第 44 轮真机实拍补齐。
