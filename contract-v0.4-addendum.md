# 契约 v0.4 增补登记（2026-12-20）

依据：烘焙实测 144 个节点带 X/Z 旋转，契约 v0.3 仅 rotationY 有损。

## 新增字段
- 节点 transform 新增 `rotationQuat: [qx, qy, qz, qw]`（完整旋转四元数）。
- 向后兼容：仅 Y 轴旋转的节点可省略 rotationQuat，由 rotationY 推导；带 X/Z 旋转的节点必须写 rotationQuat，rotationY 可保留作近似参考。
- 校验：validate_scenes.py 旋转包围盒碰撞计算须用 rotationQuat（存在时优先）；四元数须归一化（模长 1±1e-3），否则报错。
- M1 解码器同步支持 rotationQuat 优先、rotationY 兜底。

## 生效
- 交付声明自 v0.4 起写「依据契约 v0.4」；M2-v2 同步生成与校验，M5/M7/M9/M11 按 v0.4 开工。
