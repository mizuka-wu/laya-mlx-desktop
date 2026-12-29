# 目标平台矩阵

对应 [issue #3](https://github.com/mizuka-wu/laya-mlx-desktop/issues/3)。
"承诺支持"必须来自实测，不是引用上游声明：本文件记录**已验证**的组合、
**不承诺**的组合，以及为什么首发只承诺**最新的 macOS 主版本 + Apple Silicon**。

核对时间：2026-12-29。

## 1. 首发承诺

| 维度 | 承诺 | 依据 |
|---|---|---|
| 操作系统 | 仅最新的 macOS 主版本（当前 27，验证环境 27.2.1） | 27 号切片 `macosx_27_0_arm64` 可用且已在包内跑通；不为老系统做多档切片 |
| 架构 | 仅 arm64（Apple Silicon） | MLX 与 `mlx-metal` 不发布 x86_64 macOS 切片；Intel 机器没有可锁定的 wheel |
| Python | 内嵌 CPython 3.13.18 | 唯一实测跑通的版本；`requires-python` 允许 3.11–3.13 |
| MLX | 0.32.5（`mlx` + `mlx-metal`） | 上游约束 `mlx>=0.32.2,<0.33` |
| 模型权重 | 不随安装包分发 | 单个 checkpoint 807 MB，见 §4 |

收窄到"最新主版本"的代价，写清楚免得后面当 bug 修：

- **构建机 = 目标系统。** 在 macOS 27 上构建、在 macOS 27 上验证、只往 macOS 27
  的机器分发；跨版本可移植性不再是约束。
- **老系统用户直接装不上。** `LSMinimumSystemVersion = 27.0` 只会被 LaunchServices
  静默拒绝，不给任何文案，所以检测与文案由 `packaging/scripts/check_env.sh` 承担：
  非 arm64（含 Rosetta）、macOS 低于下限、包内 Runtime 起不来，三种情况都会给出
  原因并以 78 退出；`laya-serve` 与 `run_spike.sh` 都跑它。#17 / #18 要把这段文案
  搬进 Tray 弹窗与安装器，#19 的必测环境里要有"低于 27 的机器"这一格。
- **每次 macOS 主版本更新都要重跑一遍验证**：新切片是否发布、
  `_MIN_MACOS_DEPLOYMENT_TARGET` 是否变化、Metal 后端是否换 ABI。
  锁死单版本不等于零维护。

## 2. MLX wheel 矩阵（PyPI 实测，0.32.5）

`mlx` 与 `mlx-metal` 都按"macOS 版本"分档发布，**同一版本号在不同机器上会装到不同的二进制**。

| 切片 | `mlx`（Python 绑定） | `mlx-metal`（Metal 后端） |
|---|---|---|
| `macosx_14_0_arm64` | 有 | 43 MiB |
| `macosx_15_0_arm64` | 有 | 43 MiB |
| `macosx_26_0_arm64` | 有 | 76 MiB |
| `macosx_27_0_arm64` | 有 | 76 MiB |

Python ABI：`cp310` / `cp311` / `cp312` / `cp313` / `cp313t` / `cp314` / `cp314t` / `cp315` / `cp315t` 都有 arm64 切片。

两条推论：

1. **Python 小版本与 MLX wheel 必须成对锁定。** MLX 的原生模块名是
   `mlx/core.cpython-313-darwin.so`（不是 `abi3`），换 Python 小版本等于换二进制；
   `numpy`、`rpds`、`cryptography`、`tokenizers` 等也带原生切片。
   因此"只升 Python 版本不动依赖"这种改动不存在，必须整层重建并重跑冒烟。
2. **构建机的 macOS 版本会改变产物。** 在 macOS 27 上构建，解析器给出的就是
   `minos 27.0` 的二进制。因为只承诺最新主版本，这不再是要绕开的问题，
   而是构建机的环境要求：在 macOS 27 上出包，产物就只给 macOS 27 用。
   `LAYA_MACOS_MIN` 默认随之取 27.0，`verify_runtime.sh` 现在拦的是
   "混进了部署目标高于 27.0 的产物"（例如在 macOS 28 beta 上构建）。

## 3. 已验证 / 未验证

| 组合 | 状态 | 记录 |
|---|---|---|
| macOS 27.2.1 + M5 Max + CPython 3.13.18 + MLX 0.32.5 | **已验证** | 见下节 |
| macOS 14 / 15 / 26 + Apple Silicon | **不承诺** | 有可用的 MLX 切片，但收窄范围后不再为其出包也不做验证；低于 27 的机器被 `LSMinimumSystemVersion` 直接拒掉 |
| macOS 27.2.1 + 3.11.18 / 3.12.16 | 未验证 | 有 wheel，但没有实测；不写进对外承诺 |
| Intel Mac | 不支持 | 无 wheel，不做兼容承诺 |

## 4. 本机验证记录

设备：MacBook Pro（Apple M5 Max，`applegpu_g17s`，128 GB 统一内存）
系统：macOS 27.2.1（Build 26B131）
Runtime：CPython 3.13.18（python-build-standalone）+ MLX 0.32.5

| 检查 | 结果 |
|---|---|
| Metal 后端可用 | `mx.is_available(gpu) = True`，`default_device = Device(gpu, 0)` |
| GPU 计算 | 2048×2048 matmul 在 GPU 上完成，校验和有限 |
| 模型加载 | `laya_mlx.Agent` 从本地目录加载 `aac6fef/laya-mlx`（fp16，807 MB） |
| 推理 | `/v1/systemone` 返回 `billing`（0.7595 / 0.1329 / 0.1076），4 次重复调用结果一致 |
| 离线 | 推理期间禁止 `socket.connect`，0 次网络尝试 |
| 包体 | `.app` 391 MB（解释器层 66 MB + 依赖层 325 MB，其中 `mlx` 占 256 MB） |
| 启动 | 冒烟四档 + HTTP + MCP 共 3.2 s；HTTP 启动到健康 ≈1 s |

模型缓存与安装包分离：807 MB 的 checkpoint 放在 `build/models/`（`.gitignore` 已覆盖
`build/`），`.app` 里没有权重。用户数据目录的正式位置由
[#14](https://github.com/mizuka-wu/laya-mlx-desktop/issues/14) 决定。

## 5. 尚未覆盖的必测环境（#19 的输入）

- 干净机器：未装 Python / Homebrew / uv 的账号（当前开发机三样都有）；
- 已有系统 Python 与 Homebrew Python 的机器（验证不会误用宿主解释器）；
- 网络中断、模型缓存已存在、下载中途断电重启；
- 端口被占用（当前 `LAYA_PORT` 可配，但"冲突即报错"由 #8 实现）；
- 磁盘空间不足、受限用户权限；
- 不同代际 M 系列（M1 → M5）各至少一台。
