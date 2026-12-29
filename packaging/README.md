# packaging

Runtime 打包与验证脚本。Phase 0 的内容都在这里；Swift 客户端在 `apps/laya-mac`（Phase 3 接入）。

## 目录

```text
packaging/
├── runtime/
│   ├── pyproject.toml        依赖层清单（进 .app 的 Python 依赖）
│   └── uv.lock               锁定的依赖图；依赖变更 = 这个文件的 diff
├── scripts/
│   ├── runtime_env.sh        Runtime 布局契约：解释器路径 / 依赖层 / 字节码策略
│   ├── check_env.sh          环境检测：架构 / 系统版本 / 包内 Runtime 能否执行
│   ├── build_runtime.sh      构建两层：解释器层 + 依赖层
│   ├── build_app.sh          把两层装进 .app，并生成服务启动器
│   ├── verify_runtime.sh     产物校验：架构 / 最低部署目标 / 签名 / 依赖混入
│   └── run_spike.sh          在 .app 内跑冒烟测试 + HTTP + MCP
└── spike/
    └── smoke_test.py         包内执行的检查：环境隔离 → Metal → 模型 → 推理
```

## 一次完整验证

```bash
brew install uv                                   # 只在第一台机器上需要
./packaging/scripts/build_runtime.sh              # 407 MB，约 6 分钟（取决于网络）
./packaging/scripts/build_app.sh                  # → build/LayaSpike.app
./packaging/scripts/verify_runtime.sh             # 产物校验
./packaging/scripts/run_spike.sh --model-root "$PWD/build/models"
```

四步都应通过。`LAYA_MACOS_MIN` 默认 27.0，与"只支持最新 macOS 主版本"一致：
构建机与目标系统同版本，所以第 4 步在 macOS 27 的机器上天然通过，
它拦的是在更新的系统上构建、或混进了跨版本 wheel 的产物。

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
