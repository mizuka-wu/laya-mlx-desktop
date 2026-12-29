# 基线：Laya-MLX commit、依赖锁定与 extras 范围

对应 [issue #1](https://github.com/mizuka-wu/laya-mlx-desktop/issues/1)。
这里是"我们锁了什么"的唯一出处：换基线时同时改本文件与
`packaging/runtime/uv.lock`，依赖变更通过 lockfile diff 追踪。

核对时间：2026-12-29，机器：MacBook Pro（Apple M5 Max，128 GB，macOS 27.2.1）。

## 1. 固定基线

| 项 | 值 | 说明 |
|---|---|---|
| Laya-MLX commit | `c290ba1ba098b658894d093c806779f6320055b2` | 2026-12-10 的 `main`（PR #61 合并） |
| 发行版本 | 0.13.0 | 仓库 `pyproject.toml` 里的包版本 |
| 上游 API 基线 | Laya v0.6.0 | `laya_mlx/fitted` 等模块按 upstream 0.6.0 行为对齐 |
| PyPI 最新发布 | 0.12.0 | **落后于 `main`** |

结论：产品包**不能从 PyPI 装 `laya-mlx`**。0.13.0 尚未发布，且 `main` 会持续漂移；
`packaging/runtime/pyproject.toml` 用 git URL + commit 固定源码，
`uv.lock` 里记录的是 commit 而不是版本号的模糊匹配。

## 2. Python 与 MLX

| 项 | 值 | 备注 |
|---|---|---|
| 内嵌 CPython | 3.13.18 | python-build-standalone `cpython-3.13.18-macos-aarch64-none` |
| `requires-python` | 上游 `>=3.11` → 构建收窄为 `>=3.11,<3.14` | 与 MLX 的 cp310–cp315 wheel 交集 |
| MLX | `mlx==0.32.5` | 只有 Python 绑定，2.3 MB |
| MLX Metal 后端 | `mlx-metal==0.32.5` | **真正的原生后端**，43–76 MiB |

两条必须记住的事实：

1. **`mlx` 不等于 MLX。** `mlx` wheel 里只有 `mlx/core.cpython-313-darwin.so`
   与 `.pyi`；Metal kernel 与 `libmlx.dylib` / `libjaccl.dylib` 在 `mlx-metal` 里
   （`mlx` 的 `Requires-Dist: mlx-metal==0.32.5; platform_system == "Darwin"`）。
   只装 `mlx` 会得到一个"能 import 但没有后端"的 Runtime。
2. **`mlx-metal` 按 macOS 版本分档发布**：同一版本号有
   `macosx_14_0_arm64` / `macosx_15_0_arm64`（43 MiB）与
   `macosx_26_0_arm64` / `macosx_27_0_arm64`（76 MiB）四种切片。
   在 macOS 27 的构建机上不指定平台标签时，解析器会选 `macosx_27_0_arm64`，
   产物的 `minos` 就是 27.0 —— 见 R1。

`mlx/extension.py` 里的 `_MIN_MACOS_DEPLOYMENT_TARGET = "14.0"` 只说明 MLX 能跑在
14 以上。**产品只承诺最新的 macOS 主版本**（当前 27），构建机与目标系统同为
macOS 27，因此按 `macosx_27_0_arm64` 出包，不为 14 / 15 / 26 另出切片。

## 3. extras 范围

**进产品包**：`serve`（fastapi 0.170.2 / uvicorn 0.58.0 / httpx 0.29.0）+ `mcp`（mcp 2.4.1）。

**不进产品包**：`reference`、`benchmark`、`dev`、`calibration`、`langchain`、
`langgraph`、`llamaindex`、`crewai`、`agno`、`demo`、`structured`。

判断依据（不是照抄上游 pyproject，而是查过实际 import）：

- `laya_mlx` 只在 `calibrate.py` / `common.py` / `evidence.py` 里 `import torch`；
  推理主路径走 `mlx.core`。上游 `scripts/wheel_smoke.py` 自己就断言
  `torch` / `transformers` 必须缺失，否则"inference-only wheel"不成立。
- `safetensors` 不需要：权重读取走 `mx.load("model.safetensors")`（MLX 原生读取）。
- `structured` extra 不需要：`laya_mlx/structured.py` 不 `import pydantic`，
  JSON Schema 路径不依赖它。
- `mcp` extra 需要：`laya_mlx/mcp/server.py` 顶层就
  `from mcp.server.mcpserver import MCPServer`，缺包直接 ImportError。
  随它进来的是 `pydantic 2.14.4`（`mcp` 的传递依赖，不是我们主动选的）。

## 4. 锁定方案

```text
packaging/runtime/pyproject.toml   声明依赖层（48 个包）
        │ uv lock
        ▼
packaging/runtime/uv.lock          提交进仓库；依赖变更 = 这个文件的 diff
        │ uv export --frozen --format requirements.txt
        ▼
build/runtime/requirements.lock.txt  带 sha256 的构建输入（不提交）
        │ uv pip install --python <内嵌 python> --target <依赖层>
        ▼
build/runtime/layers/service/lib/python3.13/site-packages/
```

依赖层不是 venv：`--target` 装进一个 site-packages 目录，运行时用 `PYTHONPATH`
注入（见 `packaging/scripts/runtime_env.sh`）。这样 `.app` 从 DMG 挂载点搬到
`/Applications` 之后不需要重建环境，也不会把构建机的绝对路径写进产物。

## 5. 干净环境验证结果

"干净"的定义：不依赖系统 Python（`/usr/bin/python3` 不参与）、不依赖
`/opt/homebrew` 的 Python，解释器与依赖全部来自 `.app` 内部。

| 检查 | 结果 |
|---|---|
| `import mlx` + Metal 初始化 | 通过；`mx.is_available(gpu)=True`，2048² matmul 在 GPU 上完成 |
| 本地 checkpoint 加载 | 通过；`laya_mlx.Agent` 从 `build/models/laya` 加载 807 MB fp16 checkpoint |
| 离线约束 | 通过；推理期间 `socket.socket.connect` 被替换为抛错，0 次网络尝试 |
| HTTP 服务启动 | 通过；`laya-mlx-serve` 绑定 127.0.0.1，`/health` 200，`/v1/systemone` 返回 `billing` |
| MCP 服务启动 | 通过；`python -m laya_mlx.mcp.server` 完成 stdio 握手，`serverInfo = laya 0.13.0` |
| 包体大小 | `.app` 391 MB（解释器层 66 MB + 依赖层 325 MB） |
| 冷启动 | 包内冒烟四档 + HTTP + MCP 共 3.2 s；HTTP 启动到健康 ≈1 s（含 preload） |

复现命令：

```bash
./packaging/scripts/build_runtime.sh          # 构建两层
./packaging/scripts/build_app.sh              # 装进 LayaSpike.app
./packaging/scripts/verify_runtime.sh         # 产物校验
./packaging/scripts/run_spike.sh --model-root "$PWD/build/models"
```

## 6. 风险清单

| ID | 风险 | 证据 | 现在的处置 |
|---|---|---|---|
| R1 | 构建机与目标系统版本不一致 | 在 macOS 27 上构建得到 `minos 27.0` 的 `libmlx.dylib`/`libjaccl.dylib`/`core*.so`；若将来把目标放宽到更老的系统，这份产物在 14/15/26 上起不来 | 已按"只支持最新 macOS 主版本"处理：构建机 = 目标系统，`LAYA_MACOS_MIN` 默认取 27.0，`verify_runtime.sh` 逐个 Mach-O 比对 `minos`，高于目标即失败（拦的是"在更新的系统上构建"或"混进了跨版本产物"）。放宽范围时才需要钉 `macosx_14_0_arm64` wheel，`uv pip install --python-platform` 那条路走不通（只接受 `aarch64-apple-darwin`，等价 13.0，MLX 无该切片） |
| R2 | 包体过大 | `.app` 391 MB，其中 `mlx` 一个包占 256 MB（依赖层的 79%）；模型 807 MB 另算 | 模型与安装包分离已成立（模型走 `build/models`，不进 `.app`）。`LAYA_RUNTIME_STRIP=1` 实测只省 14 MB（407 → 392 MB，3.5%），裁剪后仍可 import 与跑 Metal，但不构成有效杠杆。收窄到最新系统后也没有"换 43 MiB 的 `mlx-metal` 切片"这条退路，包体按 391 MB 规划 |
| R3 | 默认监听 0.0.0.0 | `laya_mlx/serve.py` 的 `LAYA_HOST` 默认值是 `0.0.0.0` | 包内启动器 `laya-serve` 把 `LAYA_HOST` 默认改成 `127.0.0.1`；Swift 端（#6/#17）必须沿用这条，且端口冲突不得静默换端口 |
| R4 | 往已签名的 `.app` 里写 `__pycache__` | 签名后包内写入会破坏密封范围 | `PYTHONDONTWRITEBYTECODE=1` 由 `runtime_env.sh` 统一设置；`run_spike.sh` 比较运行前后的 `__pycache__` 数量 |
| R5 | checkpoint 自带的 temperature 越界 | 加载 `aac6fef/laya-mlx` 时 `agent.py:241` 警告 `choice:11+` 的 temperature 0.1006 被 clamp 到 0.5 | 上游行为，不是打包缺陷；但会影响 `confidence` 的可信度，写进用户文档前要先确认（关联 MOD-05） |
| R6 | `LAYA_EXTRA_MODELS` 里的路径写进 HTTP 响应 | `/v1/systemone` 的 `routing.repo` 回显了 checkpoint 的绝对路径 | 诊断包导出（#11）与 API contract（#16）需要决定是否脱敏 |
