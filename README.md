# laya-mlx-desktop

Laya-MLX 本地服务化与 macOS Tray 客户端改造的规划与跟踪仓库。

目标：把 Laya-MLX 从"开发者命令行工具"改造成面向 Apple Silicon Mac 用户的本地推理服务产品 —— 用户下载安装一个 macOS 应用即可启动和管理 Laya 服务，不需要自行安装、配置 Python、MLX 或项目依赖。

完整背景与决策依据见 [docs/laya-mlx-local-service-tray-refactor-report.md](docs/laya-mlx-local-service-tray-refactor-report.md)。实现 backlog 拆在本仓库的 [19 个 issues](https://github.com/mizuka-wu/laya-mlx-desktop/issues) 里。

## 技术路线

- 保留现有 Python/MLX 推理实现，**不重写推理引擎**。
- 将 CPython、Laya-MLX 及其运行依赖打包进 `.app`（不是"把 Python 编译成原生程序"，而是交付一套锁定并验证过的 Python 运行环境）。
- Swift + SwiftUI 实现菜单栏客户端（Tray）。
- Swift 进程管理器负责启动、停止、健康检查、日志与异常恢复。
- HTTP/MCP 服务复用仓库已有实现。
- 模型权重与安装包分离，首次使用时下载并缓存。
- **模型下载**：支持 HuggingFace 和 ModelScope（魔搭），可配置镜像端点，带进度追踪与任务管理。

## 首发范围

| 项目 | 第一阶段 |
|---|---|
| 操作系统 | 仅最新的 macOS 主版本（首发为 macOS 27；不再承诺 14+） |
| CPU | Apple Silicon（arm64，M 系列） |
| Python | 内嵌 CPython 3.11 或经验证的更新版本 |
| 推理后端 | MLX |
| 网络 | 默认仅 localhost |
| 模型来源 | Hugging Face Hub，支持本地模型路径 |
| 安装方式 | 签名 + Notarization 后的 DMG |

## 暂不纳入首发范围

低于 27 的 macOS、Windows / Linux、Intel Mac、云端模型托管、多用户远程服务、复杂模型市场、推理引擎重写、自定义 Metal Kernel 优化。

低于 27 的 macOS 不再纳入范围：MLX 有可用的 14 / 15 / 26 号 wheel 切片，但收窄后
不为它们单独出包与验证；`LSMinimumSystemVersion` 取 27.0，老系统上直接拒绝启动。

MVP 阶段也不做：完整 Web 管理后台、复杂用户权限、多实例集群、在线模型市场、自动更新 Python 依赖、运行时动态安装任意 Python 包。

## 目标架构

```text
Laya.app
├── Tray Client (SwiftUI)        菜单栏状态 / Start-Stop-Restart / 模型管理 / 日志 / 设置 / 下载
├── Process Manager (Swift)      Runtime 路径解析 / 子进程启停 / 健康检查 / 端口冲突 / 日志 / 崩溃恢复
└── Contents/Resources/Python/   CPython Runtime + Python dependency layers + Laya-MLX package + Admin API

独立后台服务进程
└── laya-mlx-serve               HTTP API / Router / Model Loader / MLX inference / Model Cache / Health Endpoint / Admin API (/admin/*)
```

### 关键架构约束

1. **Tray 与 Runtime 解耦**（最重要的约束）：Tray 是管理界面，不是推理运行时；Python 服务是独立子进程，不依赖 Tray 的内存状态。
2. **状态以实际进程 + 健康检查为准**：不能仅凭 PID 文件判断服务正常；Tray 重开时通过 PID、健康检查与状态接口重新发现服务。
3. **区分"服务可用"与"模型就绪"**：`process_status` / `service_status` / `model_status` / `model_download_status` 四层状态各自独立。
4. **可变数据不进 `.app`**：`~/Library/Application Support/Laya/{config,logs,models,cache,runtime-state}`。
5. **默认仅监听 `127.0.0.1`**：局域网访问必须用户显式启用并配访问控制；端口冲突不得静默切换端口。

## Backlog

按 Phase 拆分，每个 issue 自带验收标准与前置依赖。

| Phase | # | Issue |
|---|---|---|
| 0 基线 | [#1](https://github.com/mizuka-wu/laya-mlx-desktop/issues/1) | 固定基线：Laya-MLX commit、依赖锁定与 extras 范围 |
| 0 Spike | [#2](https://github.com/mizuka-wu/laya-mlx-desktop/issues/2) | 内嵌 CPython + MLX 在 App Bundle 内跑通推理（**关键门槛**） |
| 0 基线 | [#3](https://github.com/mizuka-wu/laya-mlx-desktop/issues/3) | 确认目标平台矩阵：macOS 最低版本 / Apple Silicon / MLX wheel / Python ABI |
| 1 Packaging | [#4](https://github.com/mizuka-wu/laya-mlx-desktop/issues/4) | packaging 目录与 Python Runtime 分层构建 + 产物校验 |
| 2 Runtime | [#5](https://github.com/mizuka-wu/laya-mlx-desktop/issues/5) | Swift Runtime resolver：Bundle 内 Python 路径与环境变量解析 |
| 2 Process | [#6](https://github.com/mizuka-wu/laya-mlx-desktop/issues/6) | Process Manager 与服务生命周期状态机 |
| 2 Process | [#7](https://github.com/mizuka-wu/laya-mlx-desktop/issues/7) | 状态协议：区分 process / service / model / model_download |
| 2 Process | [#8](https://github.com/mizuka-wu/laya-mlx-desktop/issues/8) | 端口冲突检测与日志收集 |
| 3 Tray | [#9](https://github.com/mizuka-wu/laya-mlx-desktop/issues/9) | 菜单栏主菜单 + Dashboard |
| 3 Tray | [#10](https://github.com/mizuka-wu/laya-mlx-desktop/issues/10) | Models 页面：已安装模型、下载进度、删除/默认、本地模型目录 |
| 3 Tray | [#11](https://github.com/mizuka-wu/laya-mlx-desktop/issues/11) | Logs 面板 + 诊断包导出 |
| 3 Tray | [#12](https://github.com/mizuka-wu/laya-mlx-desktop/issues/12) | Settings：开机启动、退出后服务存活、端口、缓存目录、自动重启、网络范围、日志级别 |
| 4 Models | [#13](https://github.com/mizuka-wu/laya-mlx-desktop/issues/13) | 模型下载与缓存：可恢复下载、缓存校验、模型就绪状态 ✅ |
| 4 Data | [#14](https://github.com/mizuka-wu/laya-mlx-desktop/issues/14) | 本地数据目录迁移到 ~/Library/Application Support/Laya |
| 4 CLI | [#15](https://github.com/mizuka-wu/laya-mlx-desktop/issues/15) | CLI 统一控制入口（start/stop/restart/status/logs/models/doctor） |
| 4 API | [#16](https://github.com/mizuka-wu/laya-mlx-desktop/issues/16) | API contract 与版本策略（HTTP + MCP） |
| 5 Security | [#17](https://github.com/mizuka-wu/laya-mlx-desktop/issues/17) | 默认仅监听 127.0.0.1；局域网访问需显式启用 + 访问令牌 |
| 5 Release | [#18](https://github.com/mizuka-wu/laya-mlx-desktop/issues/18) | Release 构建：Developer ID 签名 + Notarization + DMG |
| 5 Test | [#19](https://github.com/mizuka-wu/laya-mlx-desktop/issues/19) | 测试分层与必测环境矩阵 + 性能稳定性门槛 |

关键路径：#1 → #2（Spike 门槛，不通过则停下重排期）→ #4 → #5 → #6 → #7 → #9 / #13 / #15。其余：#3 依赖 #1；#8 #12 #14 依赖 #6 #7；#10 依赖 #13；#11 依赖 #8；#16 依赖 #1；#17 依赖 #12；#18 依赖 #4 + #5；#19 依赖 #2 + #4 + #6。

### Phase 0 状态（2026-12-29）

**Spike 门槛通过。** 在 `.app` 内嵌的 CPython 3.13.18 + MLX 0.32.5 上完成
Metal 初始化、本地 checkpoint（807 MB fp16）加载与真实推理，HTTP 与 MCP
两个服务入口都已在包内环境启动。结论与风险见
[docs/baseline.md](docs/baseline.md)、[docs/platform-matrix.md](docs/platform-matrix.md)，
复现步骤见 [packaging/README.md](packaging/README.md)。

HTTP 与 MCP 的接口形状、错误语义与版本策略见 [docs/api-contract.md](docs/api-contract.md)：
桌面端只消费 `/health`，其余三条推理路径是给调用方直连用的。

测试分层、必测环境矩阵与性能门槛见 [docs/testing.md](docs/testing.md)：
`packaging/scripts/perf.sh` 跑其中能在开发机上自动跑的那几条，跑不满的（干净机器
安装、8 小时运行、Intel 与低版本 macOS）在那一份里逐条标了"没测"。

范围已收窄为**只支持最新的 macOS 主版本（macOS 27）+ Apple Silicon**：构建机与
目标系统同版本，不再为 macOS 14 / 15 / 26 出包。R1 因此从发布阻塞项降级为
构建机环境要求（在 macOS 28 beta 上出包会被 `verify_runtime.sh` 拦下）。

### 模型下载功能（2026-12-31）

**已实现并集成。** 支持从 HuggingFace 和 ModelScope（魔搭）下载模型，带进度
追踪、速度显示、ETA 估算与任务管理。详见 [docs/model-download-design.md](docs/model-download-design.md)
与 [docs/integration-guide.md](docs/integration-guide.md)。

核心特性：
- **双源支持**：HuggingFace（默认）+ ModelScope（可选依赖）
- **镜像配置**：可配置 endpoint（如 hf-mirror.com），解决国内访问问题
- **任务管理**：进度、速度、ETA、取消、持久化
- **UI 集成**：Models 面板下载入口 + Settings 端点配置

技术实现：
- Python 侧：`packaging/runtime/admin/` 模块，通过 monkey-patch 挂载到 serve
- Swift 侧：`ModelDownloadService` actor + SwiftUI 下载界面
- 构建集成：`build_runtime.sh` 自动复制 admin 模块，`build_app.sh` 使用集成包装器

## 排期参考

| 交付级别 | 估算 |
|---|---:|
| 打包技术验证 | 2–4 个工作日 |
| 内部 MVP（能安装、启动、调用） | 2–3 周 |
| 可公开分发的 macOS MVP | 4–6 周 |
| 更成熟的正式版本 | 6–8 周以上 |

Phase 0 的打包 Spike 是决定后续排期的关键门槛：只要能在没有系统 Python 的 Apple Silicon Mac 上，用 App 内嵌 Python 成功加载 MLX、加载模型并完成推理，就可以进入 Swift Tray 与正式打包阶段。

## 参考

- [Laya-MLX](https://github.com/mizorewww/laya-mlx) — 被改造的项目
- [oMLX](https://github.com/jundot/omlx) — 参考实现（参考其架构与构建机制，不是照搬工程结构）
- [oMLX 源码入口](https://github.com/jundot/omlx/tree/main/apps/omlx-mac) — `PythonRuntime.swift`（Runtime 解析）、`ServerProcess.swift`（进程生命周期）、`AppDelegate.swift`（Tray 与服务管理职责划分）、`Scripts/build.sh`（构建与签名）、`packaging/`（venvstacks 分层）

> `main` 分支会持续变化。实施时应记录 Laya-MLX 与 oMLX 的具体 commit SHA，并以固定 commit 复核源码、依赖与构建行为。
