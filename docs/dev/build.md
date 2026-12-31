# 构建指南

## 环境要求

- macOS 27+（Apple Silicon）
- Node.js >= 18（文档构建）
- Swift 5.9+（Swift 客户端）
- `uv`（Python 依赖管理）

## 完整构建

```bash
# 1. 构建 Runtime（Python 层）
./packaging/scripts/build_runtime.sh

# 2. 组装 .app
./packaging/scripts/build_app.sh

# 3. 验证产物
./packaging/scripts/verify_runtime.sh

# 4. 冒烟测试
./packaging/scripts/run_spike.sh --model-root "$PWD/build/models"
```

或一条命令：

```bash
./packaging/scripts/build_all.sh --fresh --model-root "$PWD/build/models"
```

## 构建脚本

| 脚本 | 职责 |
|---|---|
| `build_runtime.sh` | 构建解释器层 + 依赖层，写构建指纹 |
| `build_app.sh` | 组装 .app，生成服务启动器 |
| `sign_app.sh` | 逐个 Mach-O 签名 + .app 签名 |
| `build_dmg.sh` | 打 DMG，挂载后在只读环境冒烟 |
| `verify_runtime.sh` | 产物校验：架构 / 部署目标 / 签名 / 依赖 |
| `run_spike.sh` | 包内冒烟测试 + HTTP + MCP |
| `perf.sh` | 性能与稳定性门槛 |

## 依赖锁定

依赖声明在 `packaging/runtime/pyproject.toml`，锁定在 `uv.lock`：

```bash
# 改依赖后
cd packaging/runtime
uv lock
```

`build_runtime.sh` 用 `uv export --frozen` 展开 lockfile，
保证构建的依赖图与 lockfile 一致。

## Admin 模块

`packaging/runtime/admin/` 是本地新增的模型下载模块：

- `build_runtime.sh` 自动复制 `admin/` 到 site-packages
- `build_app.sh` 使用 `laya-serve-with-admin` 包装器启动服务

## 签名

```bash
export LAYA_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
./packaging/scripts/sign_app.sh build/LayaSpike.app
```

签名按**内容**找原生二进制（`file` 认魔数），从深到浅逐个签，
最后签 .app 本身。

## 产物布局

```
LayaSpike.app/Contents/
├── Info.plist
├── MacOS/LayaService                    启动 shim
└── Resources/
    ├── bin/laya-serve                   服务启动器
    ├── bin/laya-serve-with-admin        Admin API 包装器
    ├── bin/runtime_env.sh               Runtime 布局契约
    ├── bin/check_env.sh                 环境检测
    ├── bin/smoke_test.py                冒烟测试
    └── Python/
        ├── runtime/                     解释器层
        ├── layers/service/...           依赖层
        └── runtime-manifest.json        构建指纹
```

## 常见构建问题

### MLX wheel 平台标签

`mlx-metal` 按 macOS 版本分档（14/15/26/27）。构建机必须与目标系统
同版本（macOS 27），否则 `verify_runtime.sh` 会拦下 `minos` 不匹配的产物。

### 找不到 uv

```bash
brew install uv
```

### 模型文件

测试用 checkpoint 不进仓库，手动放到 `build/models/laya/`：

```bash
mkdir -p build/models/laya
curl -L -o build/models/laya/model.safetensors \
  https://huggingface.co/aac6fef/laya-mlx/resolve/main/model.safetensors
```