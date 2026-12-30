# 测试分层、必测环境矩阵与性能门槛

对应 [issue #19](https://github.com/mizuka-wu/laya-mlx-desktop/issues/19)。
验收口径只有一条：**以真实安装包在干净机器上的结果为准**，开发机上跑通不算。
所以这一份里"能自动跑"与"已经跑出过结果"是两件事，分开写。

核对时间：2026-12-30。

## 1. 测试分层

| 层 | 在哪跑 | 怎么跑 | 现在能自动跑吗 |
|---|---|---|---|
| Python 单元测试 | 上游 laya-mlx 仓库 | `uv run pytest`（不进产品包） | 是，但不在本仓库 |
| Runtime Smoke | `.app` 内 | `packaging/scripts/run_spike.sh --app <.app> [--model-root DIR]` | 是 |
| Process Manager | `apps/laya-mac` | `swift build && .build/debug/ServiceCoreChecks` | 是（40 项） |
| Runtime 解析 | `apps/laya-mac` | `.build/debug/LayaRuntimeChecks` | 是 |
| Tray UI | 手工 | 菜单栏 → 仪表盘 / 模型 / 日志 / 设置 | **否**，见 §4 |
| 安装包 E2E | 只读挂载 + 干净机器 | `packaging/scripts/build_dmg.sh` | 挂载那一半是，装到另一台机器上不是 |
| 回归 | 整条链路 | `packaging/scripts/build_all.sh --release` | 是 |

`build_all.sh` 一条命令把 2、3、4、5 层串起来：Runtime 构建 → .app 组装 → 签名 →
产物校验 → 包内冒烟 → Swift 自检 → DMG 与公证。

## 2. 必测环境矩阵

"必测"不等于"这台机器上测过"。下表最后一列写的是**这一台开发机能做到哪一步**，
做不到的那部分要么找第二台机器，要么在报告里写清"未验证"。

| 维度 | 取值 | 怎么造出来 | 这一台机器上 |
|---|---|---|---|
| 系统版本 | 承诺下限（当前 27） | 构建机与目标系统同版本 | 是 |
| 系统版本 | 低于下限 | `LSMinimumSystemVersion` 会让 LaunchServices 静默拒绝；文案由 `check_env.sh` 承担，可 `LAYA_MACOS_MIN=99` 临时抬高下限来验文案 | 能验文案，验不了真机 |
| 架构 | arm64 | 只有 Apple Silicon 在承诺范围内 | 是 |
| 架构 | Intel / Rosetta | 需要真机或 Rosetta 环境 | 否 |
| 用户环境 | 没有 Python 开发环境 | `env -i PATH=/usr/bin:/bin HOME=$HOME` 起一个收窄环境 | 近似 |
| 用户环境 | 有系统 Python / Homebrew / uv | 直接在开发机上跑（本机就有） | 是 |
| 网络 | 正常 | 默认 | 是 |
| 网络 | 中断 | `HF_HUB_OFFLINE=1` 只能挡住 HF 下载；真断网要关接口 | 近似 |
| 模型缓存 | 已有 | 先跑一次 `run_spike.sh`，缓存落在 `~/Library/Application Support/Laya/models` | 是 |
| 模型缓存 | 空 | 换掉 `HF_HOME`（`--model-root` 或 `LAYA_MODEL_CACHE` 指到临时目录） | 是 |
| 端口 | 已被占用 | 先 `python3 -m http.server 8000` 占住，再启动服务 | 是 |
| 磁盘 | 空间不足 | 只读 RAM 盘：`hdiutil attach -nomount ram://$((2*1024*1024/512))` 挂成 2 GB 后把缓存指过去 | 能造，代价大 |
| 权限 | 受限用户 | 新建一个标准管理员以外的账号装一次 | 否 |

## 3. 性能与稳定性门槛

`packaging/scripts/perf.sh` 跑这些门槛，并把设备型号、macOS 版本、Python/MLX
版本、模型、输入规模与测量边界写进报告（默认 `build/perf-<时间戳>.md`）。
门槛不满足时非 0 退出，CI 可以直接用。

| 门槛 | 数值 | 谁测 |
|---|---|---|
| 冷启动到 HTTP 健康（不含模型加载） | ≤ 15s | `perf.sh` |
| 健康检查延迟 | p95 ≤ 2s | `perf.sh` |
| 已下载模型的首次加载 | 单独记录，不设门槛 | `perf.sh` |
| 连续推理请求 | 100 次无崩溃，且内存不持续上涨 | `perf.sh --requests 100` |
| 连续运行 | 8 小时无非预期退出 | `perf.sh --soak 28800`（要人挂着跑） |
| 服务重启 | 20 次无残留进程、无端口占用 | `perf.sh --restarts 20` |
| 下载中断后恢复 | 缓存最终能过校验并正常加载 | `ModelCache` 自检（`.incomplete` 那一档） |

测量边界写进报告是因为这几个数互相不可加：冷启动不含模型加载，预载含服务
启动，健康检查延迟不含 curl 启动。把"这台机器加载 3.6 MB 权重只花 2s"当成
"服务启动很快"是这类报告最常见的错法。

**不要把 README 或这一份里某台设备的历史延迟当成对所有设备的承诺。** 换设备、
换 macOS 版本、换模型版本都要重跑。

## 4. 现在测不了什么

- **干净机器安装**（INS-01 / INS-05 的完整口径）。需要一台没装 Python、MLX、
  Homebrew 的 Mac，或者一台装了的机器 + 一个临时账号。`build_dmg.sh` 只覆盖了
  "从只读挂载里跑起来"这一半。
- **Tray UI 自动化**。只装 Command Line Tools 的机器上 XCTest 与 swift-testing
  都不可用（XCTest.framework 不随 CLT 分发，swift-testing 的宏插件也找不到），
  `swift test` 直接编译失败，所以自检做成可执行 target。代价是界面层只能手工点，
  逻辑层由 `ServiceCoreChecks` 覆盖。
- **8 小时运行**。`--soak` 有这个开关，但没人跑过就等于没有结果。
- **Intel / 低版本 macOS**。不在承诺范围内，但"给出明确提示"这一条（INS-04）
  需要真机才能验；`check_env.sh` 的 78 退出码与文案是为此准备的钩子。
