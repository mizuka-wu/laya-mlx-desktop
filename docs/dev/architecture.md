# 架构设计

## 总览

```
Laya.app
├── Tray Client (SwiftUI)        菜单栏状态 / 模型管理 / 日志 / 设置 / 下载
├── Process Manager (Swift)      Runtime 解析 / 子进程启停 / 健康检查
└── Contents/Resources/Python/   CPython Runtime + 依赖层 + Laya-MLX + Admin API

独立后台服务进程
└── laya-mlx-serve               HTTP API / Router / MLX inference / Admin API
```

## 关键设计决策

### 1. Tray 与 Runtime 解耦

Tray 是管理界面，不是推理运行时。Python 服务是独立子进程，
不依赖 Tray 的内存状态。Tray 崩了不影响正在跑的服务。

### 2. 状态以实际进程 + 健康检查为准

不能仅凭 PID 文件判断服务正常。Tray 重开时通过 PID、健康检查与
状态接口重新发现服务（SVC-05）。

### 3. 四层状态协议

- `process_status` - 进程活着没有
- `service_status` - 服务能不能用
- `model_status` - 模型加载了没有
- `model_download_status` - 模型下载了没有

各自独立，混在一起就分不清该重启还是该去下载。

### 4. 可变数据不进 .app

```
~/Library/Application Support/Laya/
├── config.json          配置
├── logs/                日志
├── models/              模型缓存
├── cache/               缓存
└── run/service.json     服务记录（PID、端口）
```

### 5. 默认仅监听 127.0.0.1

局域网访问必须用户显式启用并配访问令牌。端口冲突不得静默换端口。

## Swift 侧模块

| 模块 | 职责 |
|---|---|
| `LayaRuntime` | 解析 .app 内的 Python 路径，重建子进程环境 |
| `ServiceCore` | 服务生命周期状态机、健康检查、端口检测、进程树终止 |
| `LayaTray` | 菜单栏 UI、Dashboard、模型/日志/设置面板 |
| `laya-ctl` | CLI 统一控制入口 |

## Python 侧模块

| 模块 | 职责 |
|---|---|
| `laya_mlx.serve` | HTTP 服务（上游，不改） |
| `laya_mlx.mcp` | MCP server（上游，不改） |
| `admin` | Admin API：模型下载、配置（本地新增） |

## Admin API 集成方式

通过 monkey-patch 挂载，不修改上游代码：

```python
# admin/serve_integration.py
from laya_mlx import serve as laya_serve
from .routes import router as admin_router

original_create_app = laya_serve.create_app

def patched_create_app(router=None):
    app = original_create_app(router)
    app.include_router(admin_router)
    return app

laya_serve.create_app = patched_create_app
```

启动包装器 `laya-serve-with-admin` 先 import 这个模块再调 `main()`。

## 数据流

### 模型下载

```
Swift UI (ModelsView)
    ↓ HTTP
ModelDownloadService (Actor)
    ↓ HTTP
Python Admin API (/admin/download/*)
    ↓
DownloadManager
    ↓
HFDownloader / MSDownloader
    ↓
huggingface_hub / modelscope SDK
```

### 服务管理

```
Tray / laya-ctl
    ↓
ServiceSession (发现/起停)
    ↓
ServiceLaunch (posix_spawn + 进程组)
    ↓
laya-mlx-serve 子进程
```

## 参考

- [oMLX](https://github.com/jundot/omlx) - 参考实现
- [Laya-MLX](https://github.com/mizorewww/laya-mlx) - 上游推理引擎