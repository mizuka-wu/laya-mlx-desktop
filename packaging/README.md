# packaging

Runtime 打包与验证脚本。Swift 侧的 Runtime resolver 与 `laya-ctl` 在 `../apps/laya-mac`
（SwiftPM 包），两边共用同一套 Runtime 布局：`runtime_env.sh` 是脚本侧的单一来源，
Swift 侧以它为对照实现。

## 目录

```text
packaging/
├── runtime/
│   ├── pyproject.toml        依赖层清单（进 .app 的 Python 依赖）
│   └── uv.lock               锁定的依赖图；依赖变更 = 这个文件的 diff
├── scripts/
│   ├── runtime_env.sh        Runtime 布局契约：解释器路径 / 依赖层 / 字节码策略
│   ├── check_env.sh          环境检测：架构 / 系统版本 / 包内 Runtime 能否执行
│   ├── build_runtime.sh      构建两层：解释器层 + 依赖层，并写构建指纹
│   ├── build_app.sh          把两层装进 .app，并生成服务启动器
│   ├── build_all.sh          一条命令跑完 5 步（发版与 CI 用 --fresh）
│   ├── verify_runtime.sh     产物校验：架构 / 最低部署目标 / 签名 / 依赖混入
│   ├── verify_layer.py       拿构建指纹核对产物：依赖集合、Python ABI、体积
│   └── run_spike.sh          在 .app 内跑冒烟测试 + HTTP + MCP
└── spike/
    └── smoke_test.py         包内执行的检查：环境隔离 → Metal → 模型 → 推理
```

## 一次完整验证

```bash
brew install uv                                   # 只在第一台机器上需要
./packaging/scripts/build_all.sh --fresh --model-root "$PWD/build/models"
```

`build_all.sh` 依次跑 Runtime 构建 → .app 组装 → 产物校验 → 包内冒烟 → Swift 自检
（没有 swift 工具链时跳过最后一步）；各步也能单独跑。不带 `--fresh` 时复用
`build/runtime`（省几分钟，只适合改 Swift/UI 的开发构建），带 `--fresh` 时整层
重建 —— **发版与 CI 必须用后者**。

`LAYA_MACOS_MIN` 默认 27.0，与"只支持最新 macOS 主版本"一致：构建机与目标
系统同版本时，产物校验里的部署目标检查天然通过，它拦的是在更新的系统上
构建、或混进了跨版本 wheel 的产物。

测试用 checkpoint 不进仓库也不进 `.app`，手动放到 `build/models/laya/`：

```bash
mkdir -p build/models/laya
curl -L -o build/models/laya/model.safetensors \
  https://huggingface.co/aac6fef/laya-mlx/resolve/main/model.safetensors
```

## 两层布局

```text
LayaSpike.app/Contents/
├── Info.plist
├── MacOS/LayaService                    启动 shim（Phase 2 由 Swift Process Manager 取代）
└── Resources/
    ├── bin/laya-serve                   服务启动命令的单一来源
    ├── bin/runtime_env.sh               同一份布局契约的包内副本
    └── Python/
        ├── runtime/                     解释器层：python-build-standalone
        └── layers/service/lib/python3.13/site-packages/   依赖层
```

三条设计约束和它们的理由：

1. **依赖层不是 venv。** 用 `uv pip install --target` 装成一个 site-packages 目录，
   运行时靠 `PYTHONPATH` 注入。venv 的 `pyvenv.cfg` 与 `bin/python` 里写着构建机
   的绝对路径，`.app` 从 DMG 挂载点搬到 `/Applications` 之后会失效。
2. **不设 `PYTHONHOME`。** python-build-standalone 的解释器按可执行文件自身位置
   解析标准库（实测 `sys.prefix` 落在 `.app` 内），少一个环境变量少一个失败点。
3. **`PYTHONDONTWRITEBYTECODE=1`。** `.app` 一旦签名，往包内写 `__pycache__`
   会破坏签名密封范围；`run_spike.sh` 会比较运行前后的 `__pycache__` 数量。

## 构建指纹

`build_runtime.sh` 生成 `runtime-manifest.json`，记录 CPython 版本与 ABI、目标
macOS 档、依赖清单（`name==version`）、依赖层的文件数与字节数；`build_app.sh`
把它一并复制进 `.app`。`verify_runtime.sh` 用 `verify_layer.py` 拿这份指纹做三件
事：确认产物是为支持范围内的那档系统构建的、核对 site-packages 里的包与
lockfile 一致、核对原生模块的 ABI 标记与依赖层的 Python 版本一致。

要防的是这类漂移：手工往 `layers/` 里 `cp` 一个 wheel、换了 `uv.lock` 却复用
旧 Runtime、在别的 macOS 版本上构建。没有指纹比对，"验证过的 Runtime"和
"发出去的 Runtime"可以悄悄变成两套东西，而冒烟测试只会对前者成立。

## 环境检测

`check_env.sh` 是唯一的「这台机器能不能跑这个包」判定，三个地方共用它：

| 调用点 | 作用 |
|---|---|
| `.app` 内的 `laya-serve` | 每次启动服务前跑一遍；不满足就打印原因并以 **78** 退出 |
| `run_spike.sh` | 跑冒烟之前先判定，避免在 Intel 或低版本系统上得出「Metal 不可用」这种假结论 |
| 手动 / CI | `sh packaging/scripts/check_env.sh --target build/LayaSpike.app` |

退出码约定：**0 支持 / 78 不支持 / 1 检测本身没跑起来**。78 取的是 `EX_CONFIG`，
含义是「重试不会改变结果」——Swift 的 Process Manager（#5 / #6）读到 78 要把原因
显示出来并停在错误态，不能进重启循环；端口冲突、进程异常退出那类才需要重试。

检测项：非 Darwin、非 arm64（含 Rosetta）、macOS 低于 `LAYA_MACOS_MIN`、
包内 CPython 无法执行、Metal 后端的最低部署目标高于当前系统。最后两条是
构建机与目标系统不一致的早期信号：没有它们，用户只会看到一段
`mach-o file, but is an incompatible platform` 的 dyld 报错。

## Swift 侧

`../apps/laya-mac` 是个 SwiftPM 包，五个 target：

- `LayaRuntime`：解析 `.app` 内的 Python 路径并重建子进程环境。解析失败就报错，
  **不回退到系统 Python**；包内有内嵌 Runtime 时，任何 `LAYA_RUNTIME_DIR` 覆盖
  都排在它后面，否则"用哪个 Python"就取决于这台机器上残留了什么环境变量。
- `laya-ctl doctor runtime`：把解析结果打出来（`--bundle` 指 .app，`--runtime`
  指开发机的 Runtime 目录）。`build_all.sh` 的第 5 步会拿它对着真实产物跑一遍。
- `ServiceCore`：服务生命周期状态机、四层状态协议（process / service / model /
  model_download）、健康检查、端口占用检测、进程树终止、日志脱敏。
- `ServiceCoreChecks`、`LayaRuntimeChecks`：自检，`swift run <target>` 跑，
  失败时非 0 退出。

### ServiceCore 里几个不显然的判断

- **503 与 401 不算服务掉了**。上游 `/health` 不占 admission 槽位，503 只说明
  并发满了；配了 `LAYA_API_KEY` 时 `/health` 回 `{"status":"ok"}`（不带 `loaded`
  键），把它读成"模型未加载"会让 Tray 在模型明明已加载时长期报错。
- **健康检查连续 3 次探不到才算故障**。单 worker 池上 `/health` 会被一个大请求
  挤到排队，一次超时不代表服务死了。
- **终止走进程组**。服务会 fork 出干活的子进程，只杀父进程会留下孤儿继续占端口，
  下一次启动就撞上端口冲突。macOS 上没有"列子进程"的 API，所以用
  `posix_spawn` + `POSIX_SPAWN_SETPGROUP` 从源头解决，停止时 `killpg`。
- **僵尸进程算已退出**。子进程退出后在被人回收之前仍留在进程表里，那时
  `kill(pid, 0)` 仍然成功；只看它就会把"已经崩了"读成"还在跑"，既不报错也不重启。

没有 XCTest / swift-testing 测试 target 是刻意的：只装 Command Line Tools 的机器
上两者都不可用（XCTest.framework 不随 CLT 分发，swift-testing 的宏插件也找不到），
`swift test` 直接编译失败，所以自检做成可执行 target。

## 已知坑

**MLX 的 wheel 按 macOS 版本分档，构建机必须与目标系统同版本。** `mlx` 只是
Python 绑定，Metal 后端在 `mlx-metal` 里，而 `mlx-metal` 对同一版本号发布
`macosx_14_0` / `15_0` / `26_0` / `27_0` 四种切片，拿哪一份取决于构建机。
首发只承诺最新的 macOS 主版本，所以直接在 macOS 27 上构建、用 `minos 27.0`
那份即可，不需要跨版本可移植的 Runtime。

- 构建机要求：macOS 27 + uv。`LAYA_MACOS_MIN` 默认 27.0，`verify_runtime.sh`
  逐个 Mach-O 检查 `minos`，高于目标版本即失败（在 macOS 28 beta 上构建、
  或混进了跨版本 wheel 时会被拦下）；
- 将来若要放宽到 macOS 14+，`uv pip install --python-platform` 那条路走不通
  （只接受 `aarch64-apple-darwin`，等价 13.0，MLX 无该切片），得按 URL 显式装
  `mlx_metal-…-macosx_14_0_arm64.whl` 或在 macOS 15 的构建机上出包；那时包体
  能省 33 MB（27 号切片 76 MiB，14 号 43 MiB），而 `LAYA_RUNTIME_STRIP=1`
  那种裁剪只省 14 MB，已实测。

**服务默认监听 0.0.0.0。** `laya_mlx/serve.py` 的 `LAYA_HOST` 默认值是 `0.0.0.0`。
`laya-serve` 把默认改成 `127.0.0.1`，Swift 端必须沿用，并且端口冲突时报错而不是静默换端口。
