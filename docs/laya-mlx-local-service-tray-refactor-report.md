# Laya-MLX 本地服务化与 macOS Tray 客户端改造报告

**报告日期：** 2026-12-28  
**项目：** [mizorewww/laya-mlx](https://github.com/mizorewww/laya-mlx)  
**参考实现：** [jundot/oMLX](https://github.com/jundot/omlx)  
**范围：** 仅讨论 Laya-MLX 项目自身的产品化改造，不涉及 COSPI 或其他上层系统。

---

## 1. 执行摘要

建议将 Laya-MLX 改造为一个面向 Apple Silicon Mac 用户的本地推理服务产品：用户下载并安装一个 macOS 应用，即可启动和管理 Laya 服务，不需要自行安装、配置 Python、MLX 或项目依赖。

推荐路线：

- 保留现有 Python/MLX 推理实现，不重写推理引擎。
- 将 CPython、Laya-MLX 及其运行依赖打包进 `.app`。
- 使用 Swift + SwiftUI 实现菜单栏客户端（Tray）。
- 由 Swift 进程管理器负责启动、停止、健康检查、日志和异常恢复。
- HTTP/MCP 服务继续复用仓库已有实现。
- 模型权重与应用安装包分离，首次使用时下载并缓存。

这不是把 Python “编译成原生程序”，而是将一套经过锁定和验证的 Python 运行环境随 macOS App 一起交付。oMLX 已采用类似路线：通过 venvstacks 构建 Python 层，将 Python Runtime 和依赖放进 App Bundle，再由 Swift 应用管理服务进程。

**建议首发范围：macOS + Apple Silicon。** Intel Mac、Windows、Linux 不纳入第一阶段承诺范围。

---

## 2. 现状与改造动机

### 2.1 当前项目已经具备的基础

本次在线核对时，仓库 `main` 分支 `pyproject.toml` 显示的包版本为 **0.13.0**，README 的上游行为兼容说明指向 Laya upstream **v0.6.0**。这两个版本号分别属于 laya-mlx 自身发行版本和其跟随的上游 API/行为基线，不应混为一谈。立项时仍需固定实际 commit SHA，避免后续 `main` 分支变化导致基线漂移。

从仓库当前 `main` 分支的项目元数据和文档看，Laya-MLX 已经具备以下基础：

- 原生 MLX 推理实现；
- Python 包和 CLI 入口；
- Router、模型加载及推理接口；
- HTTP 服务入口 `laya-mlx-serve`；
- MCP 服务入口 `laya-mlx-mcp-server`；
- 可选服务依赖（FastAPI、Uvicorn、HTTPX）和 MCP 依赖；
- Hugging Face 模型下载及本地缓存能力。

当前 `pyproject.toml` 声明 Python `>=3.11`，MLX 依赖限定在 macOS ARM64 环境，并将服务与 MCP 能力作为 optional extras。对开发者而言这种依赖拆分是合理的；但对普通桌面用户而言，仍需要自行准备 Python 环境、安装对应 extras、处理依赖和启动命令。

### 2.2 当前用户体验的主要障碍

| 问题 | 用户感知 | 产品化改造 |
|---|---|---|
| Python 环境准备 | 不知道安装哪个 Python 版本 | App 内嵌 CPython |
| MLX 和原生依赖 | 安装失败或版本冲突 | 锁定依赖并在目标系统构建、验证 |
| 服务启动 | 需要终端命令和参数 | Tray 一键启动 |
| 服务状态 | 用户不知道服务是否正常 | 健康状态、端口、PID、运行时间 |
| 模型下载 | 不清楚模型在哪里、是否下载完成 | 模型管理与下载进度 |
| 进程退出 | 终端关闭或异常可能影响服务 | 独立后台进程和生命周期管理 |
| 故障诊断 | 错误信息散落在终端 | 日志面板与诊断信息 |
| 升级维护 | Python 包和依赖需要手动维护 | App 版本与 Runtime 版本一体化发布 |

### 2.3 改造目标

用户完成安装后，应能够：

1. 从 Applications 启动 Laya；
2. 在菜单栏看到 Laya 服务状态；
3. 点击 Start 启动本地服务；
4. 选择或下载模型；
5. 通过本机 HTTP API 使用 Laya；
6. 在 Tray 中查看日志、重启和停止服务；
7. 不需要安装或管理系统 Python；
8. 在关闭 Tray UI 后，服务行为符合清晰、可配置的生命周期规则。

---

## 3. 产品边界与首发平台

### 3.1 首发产品形态

交付一个标准 macOS App：

- `Laya.app`：菜单栏应用、服务管理器、内嵌 Python Runtime；
- `Laya.dmg`：面向用户的安装分发包；
- 可选 CLI：供开发者和自动化场景使用，与 Tray 共用控制逻辑。

### 3.2 首发平台建议

| 项目 | 第一阶段建议 |
|---|---|
| 操作系统 | 仅最新的 macOS 主版本（2026-12-29 决定收窄；原建议为 macOS 14+）|
| CPU | Apple Silicon（arm64，M 系列） |
| Python | 内嵌 CPython 3.11 或经验证的更新版本 |
| 推理后端 | MLX |
| 网络 | 默认仅 localhost |
| 模型来源 | Hugging Face Hub，支持本地模型路径 |
| 安装方式 | 签名、Notarization 后的 DMG |

不要仅根据 MLX 的最低版本声明就承诺所有 macOS 版本均受支持。应对最低支持系统版本、不同 M 系列设备和目标 Python/MLX wheel 做实际构建与运行验证。

> **2026-12-29 更新**：首发范围收窄为**仅最新的 macOS 主版本（macOS 27）+ Apple Silicon**。
> 依据是 MLX 0.32.5 的 arm64 wheel 按系统版本分档，在 macOS 27 上构建只会拿到
> `minos 27.0` 的二进制；与其为 14 / 15 / 26 维护多档切片，不如把构建机与目标系统
> 锁在同一版本。实测矩阵见 [platform-matrix.md](platform-matrix.md)。

### 3.3 暂不纳入首发范围

- Windows / Linux；
- Intel Mac；
- 云端模型托管；
- 多用户远程服务；
- 复杂的模型市场；
- 推理引擎重写；
- 自定义 Metal Kernel 优化（除非后续有明确性能需求）。

---

## 4. 技术选型

### 4.1 推荐技术栈

| 层 | 技术 | 选择理由 |
|---|---|---|
| 桌面客户端 | Swift + SwiftUI | 原生菜单栏体验、系统集成好 |
| 进程管理 | Swift `Process` / Foundation | 原生启动和管理子进程 |
| Python Runtime | Embedded CPython | 保留现有 Python 代码和生态 |
| Python 环境构建 | venvstacks（优先评估）或可复现的分层构建方案 | 将解释器和依赖层作为构建产物管理 |
| 依赖锁定 | `uv.lock` + 构建输入指纹 | 确保可复现和依赖变更可追踪 |
| 推理 | 现有 Laya-MLX + MLX | 不改变推理核心 |
| HTTP | 现有 FastAPI/Uvicorn 服务入口 | 避免重复造服务层 |
| MCP | 现有 MCP 服务入口 | 作为可选能力随产品依赖打包 |
| 模型下载 | 现有 Hugging Face Hub 集成 | 复用当前模型下载与缓存路径 |
| 构建 | Xcode + Python Runtime 构建脚本 | 输出 `.app` / `.dmg` |
| 分发 | Developer ID 签名 + Notarization | 降低 Gatekeeper 安装阻力 |

### 4.2 为什么选择内嵌 CPython

内嵌 CPython 的目标是让用户不需要安装 Python，但并不意味着 Python 从产品中消失。应用仍然需要维护：

- CPython 版本；
- Python 包依赖；
- MLX wheel 与原生动态库；
- Python ABI；
- macOS 部署目标；
- 代码签名和公证。

因此，必须把 Python Runtime 当作产品组成部分，而不是临时复制一个本机虚拟环境进 App。

### 4.3 方案比较

| 方案 | 优点 | 风险 / 缺点 | 结论 |
|---|---|---|---|
| 用户自行安装 Python + 安装脚本 | 开发最简单 | 没有解决核心用户痛点；环境差异大 | 不符合产品目标 |
| PyInstaller | 生态成熟、上手快 | MLX 及其原生库、动态加载和签名处理复杂；包体与运行时问题需验证 | 不作为首选 |
| 内嵌 CPython + 依赖分层 | 保留 Python 项目；运行环境可控；适合 Swift App 管理 | 构建系统和签名流程需要投入 | **推荐** |
| Swift 重写推理 | 理论上可减少 Python 依赖 | 工作量大，容易偏离上游行为，维护成本高 | 不建议 |
| Docker | 隔离性好 | Apple Silicon MLX 图形/Metal 环境和普通用户体验不理想 | 不适合作为首发桌面方案 |

### 4.4 依赖与版本策略

1. 固定 Python 小版本和 MLX 版本范围。
2. 用 lockfile 管理完整 Python 依赖图。
3. 正式包只包含运行所需 extras，不应把 `reference`、`benchmark`、开发工具等测试依赖带入产品。
4. HTTP 服务包和 MCP 包应明确是否都随产品安装；若 MCP 是可选功能，应在 UI 和文档中标明。
5. 每次依赖变更都触发 Runtime 重建、导入测试、服务启动测试和签名验证。
6. 不允许构建时静默使用开发者机器上的全局 site-packages。

---

## 5. 目标架构

```text
Laya.app
│
├── Tray Client (SwiftUI)
│   ├── 菜单栏状态
│   ├── Start / Stop / Restart
│   ├── 模型管理入口
│   ├── 日志查看
│   └── 设置
│
├── Process Manager (Swift)
│   ├── Runtime 路径解析
│   ├── 子进程启动与停止
│   ├── 健康检查
│   ├── 端口冲突检测
│   ├── 日志收集
│   └── 崩溃恢复
│
└── Contents/Resources/
    └── Python/
        ├── CPython Runtime
        ├── Python dependency layers
        └── Laya-MLX package

独立后台服务进程
└── laya-mlx-serve
    ├── HTTP API
    ├── Router / Model Loader
    ├── MLX inference
    ├── Model Cache
    └── Health Endpoint
```

### 5.1 Tray 与 Runtime 解耦

这是整个改造最重要的架构约束。

- Tray 是管理界面，不是推理运行时。
- Python 服务是独立子进程。
- Tray 退出时，应按用户设置决定服务继续运行还是停止；默认建议服务继续运行，并在退出前明确提示。
- 服务不应依赖 Tray 的内存状态。
- Tray 再次打开时，通过 PID、健康检查和服务状态接口重新发现服务状态。
- 不能仅凭 PID 文件判断服务正常，必须结合进程身份和健康检查。

### 5.2 服务进程生命周期

建议状态机：

```text
Stopped
  │ Start
  ▼
Starting
  │ process launched
  ▼
CheckingHealth
  ├── healthy ──> Running
  └── timeout/error ──> Failed

Running
  ├── Stop ──> Stopping ──> Stopped
  ├── process exits ──> Failed
  └── health lost ──> Recovering

Recovering
  ├── restart success ──> Running
  └── retry limit reached ──> Failed
```

建议默认健康检查间隔 5 秒，启动超时 60 秒（首次模型加载可能更长，服务健康和模型就绪应分开表达）。异常自动重启最多 3 次，采用递增退避；达到上限后停止自动重启并提示查看日志。

### 5.3 健康状态要区分“服务可用”和“模型就绪”

建议定义：

- `process_status`：进程是否存在；
- `service_status`：HTTP 服务是否能响应；
- `model_status`：目标模型是否已加载；
- `model_download_status`：模型下载是否完成。

不要让 `/health` 在模型尚未下载时就永久失败。可以由服务健康接口报告进程健康，同时另设 readiness 或 model 状态接口表达模型是否可推理。

### 5.4 本地数据目录

建议将可变数据放在用户 Library/Application Support，而不是 `.app` 包内：

```text
~/Library/Application Support/Laya/
├── config/
├── logs/
├── models/
├── cache/
└── runtime-state/
```

`.app` 内只放代码、解释器和固定依赖。模型、日志、配置、下载缓存均应可独立保留或清理。

### 5.5 网络与安全

- 默认监听 `127.0.0.1`。
- 不默认监听 `0.0.0.0`。
- 如果开放局域网访问，必须由用户显式启用，并提供访问令牌或其他访问控制。
- 对外暴露的 API 应有清晰的 CORS 策略。
- 不将 Hugging Face Token 写入日志或明文诊断包。
- 日志不得记录完整敏感输入，除非用户主动启用调试模式。
- 端口冲突时不得静默切换到用户不知道的端口；应显示实际端口并可复制 API 地址。

---

## 6. Tray 客户端功能范围

### 6.1 MVP 界面

**菜单栏主菜单**

- Laya 状态：Stopped / Starting / Running / Failed；
- Start / Stop / Restart；
- 当前服务地址；
- 当前模型及是否就绪；
- Open Dashboard；
- Logs；
- Settings；
- Quit。

**Dashboard**

- 服务运行状态；
- API 地址；
- 运行时间；
- 当前模型；
- 内存占用（若能可靠获取）；
- 最近错误。

**Models**

- 已安装模型；
- 模型大小；
- 下载状态和进度；
- 下载 / 删除 / 设为默认；
- 本地模型目录选择。

**Logs**

- 实时日志；
- 错误级别过滤；
- 复制日志；
- 打开日志目录；
- 导出诊断包（导出前提示可能包含路径等环境信息）。

**Settings**

- 开机启动；
- 关闭窗口后服务是否继续运行；
- 服务端口；
- 模型缓存目录；
- 自动重启；
- 网络访问范围；
- 日志级别。

### 6.2 不建议 MVP 做的内容

- 完整 Web 管理后台；
- 复杂用户权限；
- 多实例集群；
- 在线模型市场；
- 自动更新 Python 依赖；
- 运行时动态安装任意 Python 包。

---

## 7. CLI 与控制接口

建议提供统一命令：

```bash
laya start
laya stop
laya restart
laya status
laya logs
laya models list
laya models download <model>
laya models remove <model>
laya doctor
```

设计要求：

- CLI 和 Tray 调用相同的控制层或状态协议。
- CLI 不应另起一套进程状态管理。
- `laya doctor` 检查系统架构、macOS 版本、Runtime、MLX 导入、模型缓存目录、端口和签名环境。
- `status` 输出机器可读 JSON 模式，方便脚本集成。
- `start` 支持前台模式，便于开发和诊断。

HTTP API 路径、请求/响应结构应优先沿用当前服务实现。若现有 API 尚无稳定版本约定，应先补充 API contract 和版本策略，不应在桌面封装时顺手改变推理 API 行为。

---

## 8. oMLX 实现参考

oMLX 值得参考的不是 UI 外观，而是它如何把 Python 服务变成可安装的 macOS 产品。

### 8.1 推荐阅读的实现

| oMLX 文件 / 目录 | 可借鉴点 | Laya 应如何使用 |
|---|---|---|
| `apps/omlx-mac/Sources/Server/PythonRuntime.swift` | 解析 App Bundle 内的 Python Runtime，设置运行环境变量 | 实现 Laya Runtime 路径解析、`PYTHONHOME` / `PYTHONPATH` 等环境准备 |
| `apps/omlx-mac/Sources/Server/ServerProcess.swift` | 子进程生命周期、启动停止、健康检查、日志和恢复 | 实现 Laya 服务进程管理 |
| `apps/omlx-mac/Sources/App/AppDelegate.swift` | 菜单栏 App 生命周期和服务管理入口 | 参考 Tray 与服务管理器的职责划分 |
| `apps/omlx-mac/Scripts/build.sh` | App 构建、Python 层复制、依赖指纹和原生二进制签名 | 参考可复现构建、资源布局和签名检查 |
| `packaging/` | venvstacks 分层构建和 Python 依赖锁定 | 评估是否直接采用其分层打包思想 |

参考链接：

- [oMLX PythonRuntime.swift](https://github.com/jundot/omlx/blob/main/apps/omlx-mac/Sources/Server/PythonRuntime.swift)
- [oMLX ServerProcess.swift](https://github.com/jundot/omlx/blob/main/apps/omlx-mac/Sources/Server/ServerProcess.swift)
- [oMLX AppDelegate.swift](https://github.com/jundot/omlx/blob/main/apps/omlx-mac/Sources/App/AppDelegate.swift)
- [oMLX build.sh](https://github.com/jundot/omlx/blob/main/apps/omlx-mac/Scripts/build.sh)
- [oMLX packaging](https://github.com/jundot/omlx/tree/main/packaging)

### 8.2 oMLX 已经验证的关键思路

1. **Python Runtime 是 App 的资源**：将 CPython 和依赖层放入 `Contents/Resources/Python/`，而不是依赖用户机器上的 Python。
2. **依赖层可独立构建**：venvstacks 作为 Python 环境构建的单一来源，锁文件和构建指纹帮助识别依赖是否变化。
3. **Swift 管理 Python 服务**：Swift App 负责启动和管理 Python 服务，而不是把推理代码搬进 Swift。
4. **原生二进制必须处理签名**：`.so`、`.dylib` 等 Mach-O 文件需要纳入签名和分发验证。
5. **支持开发和正式构建分离**：Swift UI 可以在复用已有 Runtime 层的情况下快速构建，正式构建则重建并验证 Runtime 层。

### 8.3 不应直接照搬的部分

- oMLX 的模型管理、推理 API 和服务配置不等同于 Laya-MLX。
- oMLX 的 Python 依赖树和 MLX 版本不能直接复制。
- oMLX 当前项目可能包含额外自定义 Kernel；Laya 不应为了“对齐 oMLX”引入不需要的构建步骤。
- 不应把 oMLX 的最低系统版本直接当作 Laya 的支持版本。
- 应借鉴其架构与构建机制，而不是复制整个工程结构。

---

## 9. 实施阶段与开发任务

以下估算以一名熟悉 Swift/macOS 和 Python 打包的工程师为基础，属于初步排期，不是承诺工期。

### Phase 0：基线确认与打包 Spike（2–4 个工作日）

任务：

- 固定 Laya-MLX commit 和版本；
- 确认服务入口及必要 extras；
- 在干净的 Apple Silicon macOS 环境验证当前 HTTP/MCP 启动；
- 确认 Python、MLX、macOS 最低版本矩阵；
- 做最小 CPython + MLX 内嵌运行实验；
- 验证 MLX 动态库加载和 Metal 初始化。

交付物：

- 基线版本记录；
- 依赖锁定方案；
- Runtime 打包 Spike；
- 风险清单。

**退出条件：** 能从一个不依赖系统 Python 的测试目录启动内嵌 Python，并成功 import MLX、加载测试模型并执行推理。

### Phase 1：Runtime 打包（4–7 个工作日）

任务：

- 建立独立 packaging 目录；
- 固定 CPython；
- 构建 Python dependency layers；
- 纳入 Laya-MLX、HTTP 服务依赖和所需 MCP 依赖；
- 构建输入指纹；
- 检查 wheel 架构、Python ABI 和原生二进制；
- 将 Runtime 放入 `.app` 资源目录。

交付物：

- Runtime build script；
- lockfile；
- Runtime 目录结构；
- import / inference smoke tests。

### Phase 2：服务进程管理（3–5 个工作日）

任务：

- Swift Runtime resolver；
- Process Manager；
- 启动参数与环境变量；
- PID 和实例识别；
- 健康检查；
- 日志收集；
- 端口冲突；
- 停止和异常恢复。

交付物：

- 可独立启动的后台服务；
- 进程管理模块；
- 状态协议；
- 故障日志。

### Phase 3：Tray MVP（4–7 个工作日）

任务：

- 菜单栏入口；
- 服务状态显示；
- Start / Stop / Restart；
- API 地址展示和复制；
- 模型状态；
- 日志查看；
- 基础设置；
- Tray 关闭后的服务生命周期行为。

交付物：

- 可用的 `Laya.app`；
- 基础 UI；
- 用户操作流程。

### Phase 4：模型管理和体验完善（3–5 个工作日）

任务：

- 模型列表；
- 下载进度；
- 下载失败恢复；
- 缓存目录配置；
- 默认模型设置；
- 本地模型路径；
- 模型就绪状态。

交付物：

- Models 页面；
- 模型缓存管理；
- 首次运行引导。

### Phase 5：分发、签名和验收（4–7 个工作日）

任务：

- Release 构建；
- Developer ID 签名；
- Notarization；
- DMG；
- 干净机器安装测试；
- 升级和卸载测试；
- 最低支持系统版本测试；
- 文档和故障排查指南。

交付物：

- 可分发 DMG；
- 构建流水线；
- 测试报告；
- 用户安装文档。

### 总体估算

| 交付级别 | 估算 |
|---|---:|
| 打包技术验证 | 2–4 个工作日 |
| 内部 MVP（能安装、启动、调用） | 2–3 周 |
| 可公开分发的 macOS MVP | 4–6 周 |
| 更成熟的正式版本（升级、诊断、兼容性覆盖） | 6–8 周以上 |

排期受 MLX 原生依赖、签名和目标 macOS 版本兼容性影响较大。Phase 0 的打包 Spike 是决定后续排期的关键门槛。

---

## 10. 验收标准

验收应以真实安装包在干净机器上的结果为准，不能只以开发机运行成功为准。

### 10.1 安装与环境隔离

| ID | 验收项 | 通过标准 |
|---|---|---|
| INS-01 | 干净机器安装 | 未安装 Python、未安装 MLX 的受支持 Mac 可完成安装 |
| INS-02 | Runtime 内嵌 | App 使用自身 CPython 和依赖，不调用系统 Python |
| INS-03 | 首次启动 | 首次启动不要求用户打开终端执行 pip 命令 |
| INS-04 | 架构检查 | Apple Silicon 正确识别；不支持的架构给出明确提示 |
| INS-05 | 安装包完整性 | App 中所有必要 Python 包和原生库齐全 |

### 10.2 服务启动与生命周期

| ID | 验收项 | 通过标准 |
|---|---|---|
| SVC-01 | 启动 | 点击 Start 后服务进入 Running，健康检查成功 |
| SVC-02 | 停止 | 点击 Stop 后子进程及其子进程树正常退出 |
| SVC-03 | 重启 | Restart 可完成停止、启动和健康检查 |
| SVC-04 | Tray 退出 | 按设置执行；默认不意外终止后台服务 |
| SVC-05 | Tray 重开 | 能重新发现既有服务状态，不重复启动实例 |
| SVC-06 | 端口冲突 | 显示冲突原因，不静默占用其他端口 |
| SVC-07 | 异常退出 | 能识别服务崩溃并显示错误 |
| SVC-08 | 自动恢复 | 开启自动恢复时最多按策略重试 3 次，之后停止并提示用户 |

### 10.3 推理与模型

| ID | 验收项 | 通过标准 |
|---|---|---|
| MOD-01 | 首次下载 | 用户能在 UI 中选择模型并看到下载进度 |
| MOD-02 | 下载失败 | 网络中断后有明确错误，可重试，不产生不可用的模型记录 |
| MOD-03 | 模型缓存 | 重启 App 后不重复下载完整模型 |
| MOD-04 | 模型加载 | 模型状态从 Not Loaded 正确变为 Ready |
| MOD-05 | 推理正确性 | 同一模型、输入和配置下，HTTP 服务结果与当前 CLI/Python 基线一致（允许已知浮点差异） |
| MOD-06 | 本地模型 | 支持文档承诺的本地模型路径或明确说明暂不支持 |

### 10.4 API 与 MCP

| ID | 验收项 | 通过标准 |
|---|---|---|
| API-01 | HTTP 健康检查 | 服务启动后健康接口返回成功 |
| API-02 | 推理 API | 通过 localhost 请求完成一次真实推理 |
| API-03 | 错误处理 | 非法输入、模型未就绪、模型不存在均返回可理解错误 |
| API-04 | MCP | 若产品承诺 MCP，随包安装后可独立启动并完成协议握手和工具调用 |
| API-05 | API 稳定性 | 桌面封装不破坏现有 API 请求/响应契约 |

### 10.5 安全与分发

| ID | 验收项 | 通过标准 |
|---|---|---|
| SEC-01 | 默认监听地址 | 默认仅绑定 `127.0.0.1` |
| SEC-02 | 局域网访问 | 只有用户主动开启后才开放，并具备访问控制 |
| SEC-03 | Token 保护 | Hugging Face Token 不出现在普通日志中 |
| SEC-04 | 签名 | App 和内嵌 Mach-O 文件通过签名验证 |
| SEC-05 | 公证 | Release DMG 完成 Apple Notarization |
| SEC-06 | 卸载 | 明确区分删除 App 与删除模型/用户数据 |
| SEC-07 | 升级 | 升级 App 不意外删除用户模型和配置 |

### 10.6 建议的性能与稳定性门槛

以下是项目验收建议值，应在 Phase 0 的目标设备上建立基线后确认：

- 冷启动（不含首次模型下载）到 HTTP 服务健康：目标不超过 15 秒；
- 服务已启动时健康检查：目标不超过 2 秒；
- 已下载模型的首次加载：单独记录，不与服务进程启动时间混为一谈；
- 连续 100 次有效推理请求：无崩溃、无资源持续增长趋势；
- 连续运行 8 小时：无非预期退出；
- 服务重启 20 次：无残留进程、端口占用或状态错乱；
- 下载中断并恢复：模型缓存最终可通过校验并正常加载。

性能验收必须记录设备型号、macOS 版本、Python/MLX 版本、模型版本、输入规模和测量边界。不能直接把 README 中某台设备的历史推理延迟作为所有用户设备的承诺。

---

## 11. 测试策略

### 11.1 测试分层

1. **Python 单元测试**：沿用现有测试，确保封装不改变推理行为。
2. **Runtime Smoke Test**：在 App Bundle 内的 Python 下执行 import、MLX 初始化、模型加载和推理。
3. **Process Manager 测试**：模拟端口冲突、启动失败、健康检查超时、异常退出。
4. **Tray UI 测试**：验证状态与进程状态一致。
5. **安装包 E2E**：在没有 Python 开发环境的干净 macOS 用户环境安装 DMG 并完成推理。
6. **回归测试**：每次升级 Python、MLX 或原生依赖后执行完整矩阵。

### 11.2 必测环境矩阵

至少覆盖：

- 最低支持 macOS 版本 + Apple Silicon；
- 当前主流 macOS 版本 + Apple Silicon；
- 不同代际 M 系列设备（条件允许）；
- 新用户无 Python 环境；
- 已有系统 Python、Homebrew、uv 等开发环境；
- 网络正常、网络中断、模型缓存已存在；
- 端口已被占用；
- 用户权限受限或磁盘空间不足。

---

## 12. 风险与应对

| 风险 | 影响 | 应对 |
|---|---|---|
| MLX wheel / macOS 兼容矩阵变化 | 某些系统无法安装或运行 | 锁版本；建立目标系统构建与测试矩阵 |
| Python ABI 不匹配 | 原生扩展无法加载 | 构建时和打包后都校验 ABI |
| Mach-O 签名遗漏 | App 启动或公证失败 | 扫描 `.so` / `.dylib` 等文件并纳入签名 |
| Python 路径解析错误 | App 找不到标准库或依赖 | Runtime resolver 独立测试，禁止依赖开发机环境变量 |
| Tray 与服务状态不一致 | 用户误操作或重复启动 | 状态以实际进程 + 健康检查为准 |
| 模型下载失败 | 首次使用体验差 | 可恢复下载、缓存校验、清晰错误提示 |
| App 包体过大 | 下载和安装体验差 | 模型与 App 分离；评估依赖层裁剪 |
| 系统升级造成兼容问题 | 已安装产品不可用 | 明确支持矩阵和回归策略 |
| 自动重启形成循环 | CPU/内存消耗 | 限次重试、递增退避、失败后停止 |

---

## 13. 项目目录建议

不建议将所有打包和 macOS 代码塞进 `laya_mlx` 推理包。可采用独立目录：

```text
laya-mlx/
├── laya_mlx/                 # 现有 Python 推理与服务代码
├── tests/
├── docs/
├── packaging/
│   ├── venvstacks.toml       # 若采用 venvstacks
│   ├── build_runtime.py
│   ├── verify_runtime.py
│   └── requirements/
├── apps/
│   └── laya-mac/
│       ├── Package.swift
│       ├── Sources/
│       │   ├── App/
│       │   ├── Server/
│       │   ├── Runtime/
│       │   └── Models/
│       └── Resources/
├── scripts/
│   ├── build_app.sh
│   ├── sign_app.sh
│   └── package_dmg.sh
└── pyproject.toml
```

具体目录可以按现有仓库结构调整。核心是将推理代码、Runtime 构建、macOS UI 和分发流程分层。

---

## 14. 最终建议与决策清单

### 建议直接确定的决策

1. 首发只支持 macOS Apple Silicon。
2. 使用 SwiftUI 做菜单栏客户端。
3. 使用内嵌 CPython，不要求用户安装 Python。
4. 保留当前 Laya-MLX 推理核心和服务入口。
5. 服务进程独立于 Tray UI。
6. 模型权重不打入 App 安装包。
7. 默认只监听 localhost。
8. 用可复现的 Runtime 构建和依赖锁定管理 Python 环境。
9. 先做打包 Spike，再进入完整 Tray 开发。
10. 以干净机器安装后的端到端推理作为最终验收，而不是只看开发机运行。

### 开始开发前必须验证的事项

- 当前 `main` 分支的服务入口和 optional extras 是否能在干净环境正常运行；
- 选定的 CPython 版本是否存在兼容的 MLX wheel；
- 目标 macOS 最低版本是否能运行该 MLX 版本；
- 内嵌 Runtime 的原生依赖能否完成签名和 Notarization；
- 当前模型下载和缓存路径是否支持稳定的用户数据目录；
- HTTP / MCP 是否需要作为同一个安装包的默认能力。

### 结论

这个改造方向可行，且不需要重写 Laya-MLX 的推理核心。真正的工程难点是 **MLX + CPython 的可分发运行时、原生二进制签名、后台服务生命周期和干净机器验收**。

建议先完成 2–4 个工作日的 Runtime 打包 Spike。只要能在没有系统 Python 的 Apple Silicon Mac 上，使用 App 内嵌 Python 成功加载 MLX、加载模型并完成推理，就可以进入 Swift Tray 和正式打包阶段。

---

## 15. 参考资料

### Laya-MLX

- [GitHub 仓库](https://github.com/mizorewww/laya-mlx)
- [pyproject.toml](https://github.com/mizorewww/laya-mlx/blob/main/pyproject.toml)
- [使用文档](https://github.com/mizorewww/laya-mlx/blob/main/docs/USAGE.md)
- [文档索引](https://github.com/mizorewww/laya-mlx/blob/main/docs/README.md)
- [Benchmark 文档](https://github.com/mizorewww/laya-mlx/blob/main/BENCHMARKS.md)

### oMLX

- [oMLX GitHub 仓库](https://github.com/jundot/omlx)
- [PythonRuntime.swift](https://github.com/jundot/omlx/blob/main/apps/omlx-mac/Sources/Server/PythonRuntime.swift)
- [ServerProcess.swift](https://github.com/jundot/omlx/blob/main/apps/omlx-mac/Sources/Server/ServerProcess.swift)
- [AppDelegate.swift](https://github.com/jundot/omlx/blob/main/apps/omlx-mac/Sources/App/AppDelegate.swift)
- [macOS build.sh](https://github.com/jundot/omlx/blob/main/apps/omlx-mac/Scripts/build.sh)
- [packaging 目录](https://github.com/jundot/omlx/tree/main/packaging)

> 注：仓库的 `main` 分支会持续变化。实施时应记录 Laya-MLX 和 oMLX 的具体 commit SHA，并以固定 commit 复核源码、依赖和构建行为。
