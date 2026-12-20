# 装配交接（2026-12-21）

## 状态
- 工程装配完成并提交在本地分支 `assembly-ci`（提交 500819b，目录 `assembly-repo/`，含 .git）。
- **CI 未触发**：本机无 GitHub 凭据（gh 未登录，git push 报 could not read Username）。需有凭据的一方推送。

## 推送步骤（有凭据者执行）
```sh
cd ~/workspace/manor-ios-app/assembly-repo
git push origin assembly-ci
```
推送后 GitHub Actions 自动触发 `.github/workflows/build.yml`（push 到 assembly-ci 且路径含 native-app/**）。
注意：assembly-repo 是独立历史的仓库（与远程 main 无共同祖先）。推送 assembly-ci 分支本身无冲突；
合并到 main 时建议：先在远程 main 上检出，再把 native-app/、.github/workflows/build.yml、EXCHANGE.md 三处文件拷入提交（不要直接 merge 无共同祖先的历史）。
备选：解压 assembly-ci.zip 后同上；或应用 assembly-ci.patch。

## CI 迭代约定
- 编译门禁：xcodebuild build（generic/platform=iOS，CODE_SIGNING_ALLOWED=NO）。单测首跑 continue-on-error，绿后去掉该行改阻断。
- 错误归属：M1/Glue/Tests/project.yml 归 Muse 直接修；M5/M7/M8/M9 实质错误登记 EXCHANGE（文件/行/报错）回派对方 AI，集成级小修（import、参数顺序、命名冲突）可直接修并登记。
- 首跑重点观察：RealityKit 细节 API（DirectionalLightComponent.isRealTimeShadowEnabled、PhysicsBodyComponent(mode:)、光源组件初始化签名、RealityView 虚拟相机）、M9 流式下载、M7 HUD 签名。

## 本机已做的验证（非真编译）
- 静态审计全过：类型重名 0、成员初始化顺序（发现并修 M5 桥 2 处）、跨文件引用无悬空、括号平衡、Combine 缺失导入（修 6 处）、成员初始化被自定义 Decodable init 抑制（发现并修 M1 LightData 1 处，提交 cdb9223）。
- 本机无 Swift/Xcode，真编译结果以 CI 为准；不得据静态审计宣称编译通过。
