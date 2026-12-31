# Admin API

Admin API 由 `admin/routes.py` 提供，用于模型下载与配置管理。

通过 monkey-patch 挂载到 `laya_mlx.serve` 的 FastAPI app 上，不修改上游代码。

## 端点

| 路径 | 方法 | 用途 |
|---|---|---|
| `/admin/health` | GET | 健康检查 |
| `/admin/config` | GET / POST | 读取 / 更新配置 |
| `/admin/download/hf` | POST | 发起 HuggingFace 下载 |
| `/admin/download/ms` | POST | 发起 ModelScope 下载 |
| `/admin/download/tasks` | GET | 列出所有任务 |
| `/admin/download/tasks/{id}` | GET | 查询单个任务 |
| `/admin/download/cancel/{id}` | POST | 取消下载 |

## 配置

### 读取配置

```bash
curl http://127.0.0.1:8000/admin/config
```

### 更新配置

```bash
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{
    "huggingface": {
      "endpoint": "https://hf-mirror.com",
      "token": ""
    },
    "modelscope": {
      "endpoint": ""
    },
    "default_source": "huggingface"
  }'
```

配置存储在 `~/Library/Application Support/Laya/config.json`。

## 下载

### HuggingFace

```bash
curl -X POST http://127.0.0.1:8000/admin/download/hf \
  -H "Content-Type: application/json" \
  -d '{
    "repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit",
    "files": ["model.safetensors", "config.json"]
  }'
```

`files` 可选，不填下载整个仓库。

### ModelScope

```bash
curl -X POST http://127.0.0.1:8000/admin/download/ms \
  -H "Content-Type: application/json" \
  -d '{
    "repo_id": "qwen/Qwen2.5-7B-Instruct-GPTQ-Int4"
  }'
```

ModelScope 是可选依赖，未安装时返回 501。

## 任务状态

每个任务包含：

```json
{
  "task_id": "uuid",
  "repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit",
  "source": "huggingface",
  "status": "downloading",
  "progress": 45.2,
  "total_size": 4200000000,
  "downloaded_size": 1900000000,
  "speed_bps": 52428800,
  "eta_seconds": 44,
  "error": "",
  "files": null,
  "created_at": 1704067200.0,
  "started_at": 1704067201.0,
  "completed_at": null
}
```

| status | 含义 |
|---|---|
| `pending` | 已入队，还没开始 |
| `downloading` | 正在下载 |
| `completed` | 下载完成 |
| `failed` | 下载失败（看 `error`） |
| `cancelled` | 已取消 |

## 取消

```bash
curl -X POST http://127.0.0.1:8000/admin/download/cancel/<task_id>
```

## 健康检查

```bash
curl http://127.0.0.1:8000/admin/health
# {"status":"ok","modelscope_available":false}
```

`modelscope_available` 表示 ModelScope SDK 是否已安装。

## 设计决策

1. **不修改上游代码** - monkey-patch 挂载，保持与 laya-mlx 上游兼容
2. **无鉴权** - 默认仅 localhost 可用
3. **任务持久化** - 存储在 `<cache>/.download_tasks.json`，重启后未完成任务标记为"被中断"
4. **ModelScope 可选** - 不装 `modelscope` 包时返回 501

## 详细文档

- [设计文档](https://github.com/mizuka-wu/laya-mlx-desktop/blob/main/docs/model-download-design.md)
- [API 契约](https://github.com/mizuka-wu/laya-mlx-desktop/blob/main/docs/api-contract.md)