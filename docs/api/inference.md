# 推理 API

推理 API 由 `laya_mlx/serve.py` 提供，是 Laya 的核心接口。

## 端点

| 路径 | 方法 | 用途 |
|---|---|---|
| `/health` | GET | 存活 + 模型状态 |
| `/v1/route` | POST | 路由决策 |
| `/v1/systemone` | POST | 一次推理 |
| `/v1/systemone/batch` | POST | 批量推理 |

## 认证

配置了 `LAYA_API_KEY` 时，推理请求需要带 Bearer token：

```bash
curl -H "Authorization: Bearer $LAYA_API_KEY" \
  http://127.0.0.1:8000/v1/systemone
```

`/health` 例外：存活探测不需要凭据（容器探针、k8s liveness 都不带凭据）。

## /health

```json
{
  "status": "ok",
  "loaded": ["english"],
  "revisions": {"english": null},
  "device": "gpu",
  "device_is_preference": false,
  "checkpoint_devices": {"english": "gpu"},
  "cpu_fallbacks": {}
}
```

| 键 | 含义 |
|---|---|
| `status` | 恒为 `ok` |
| `loaded` | 常驻内存的 checkpoint 名（可能不存在） |
| `device` | 实际算力位置 |
| `device_is_preference` | true = 只是配置偏好 |
| `cpu_fallbacks` | 每个 checkpoint 的 CPU 回退统计 |

## /v1/systemone

一次推理请求：

```bash
curl -X POST http://127.0.0.1:8000/v1/systemone \
  -H "Content-Type: application/json" \
  -d '{
    "state": "The customer requests a refund for a duplicate charge.",
    "questions": {
      "department": {
        "type": "choice",
        "instructions": "Which team should handle this?",
        "criteria": ["billing", "technical", "other"]
      }
    },
    "model": "laya"
  }'
```

响应：

```json
{
  "model": "laya-rl-agent",
  "answers": {
    "department": {
      "type": "choice",
      "choice": "billing",
      "probabilities": {"billing": 0.76, "technical": 0.13, "other": 0.11},
      "confidence": 0.3486
    }
  },
  "usage": {...},
  "routing": {...}
}
```

## 请求限制

| 限制 | 值 |
|---|---|
| 最多问题数 | 64 |
| state 最大字符数 | 50000 |
| 请求体最大字节 | 2 MiB |
| 最大并发 | 16（`LAYA_MAX_CONCURRENT`） |
| 读 body 超时 | 10s（`LAYA_BODY_READ_TIMEOUT`） |

超限返回 413 / 422，不重试。

## 错误码

| 码 | 含义 | 处理 |
|---|---|---|
| 400 | 请求体形状不对 | 不重试 |
| 401 | 凭据不对 | 提示"凭据不对" |
| 408 | 读 body 超时 | 记警告 |
| 413 | 超限 | 不重试 |
| 422 | 字段校验失败 | 不重试 |
| 500 | 推理失败 | 按重启策略处理 |
| 503 | 并发满（带 `Retry-After: 1`） | **不算故障** |

## 503 的特殊性

单 worker 池上 `/health` 会被大请求挤到排队。503 只说明并发满了，
**不是服务掉了**。连续 3 次探不到才算故障。

## 批量推理

`/v1/systemone/batch` 接收 `states` + `questions` 数组：

```bash
curl -X POST http://127.0.0.1:8000/v1/systemone/batch \
  -H "Content-Type: application/json" \
  -d '{
    "states": ["state1", "state2"],
    "questions": {...}
  }'
```

批量受 token 预算限制（`LAYA_MAX_BATCH_TOKENS`，默认 131072），
超预算自动分块，不拒绝请求。