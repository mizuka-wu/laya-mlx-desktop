# 高级配置

## 缓存目录

### 修改模型缓存目录

```bash
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{"model_cache": "/Volumes/External/models"}'
```

或者在 Settings → 端口与目录 中修改。

### 缓存目录结构

```
<cache>/
├── hub/
│   └── models--<org>--<name>/
│       ├── refs/main
│       ├── snapshots/<revision>/
│       └── blobs/<etag>
└── .download_tasks.json    任务持久化
```

## 并发控制

限制同时进行的推理请求数：

```bash
export LAYA_MAX_CONCURRENT=8
```

默认 16。每个请求最多缓冲 2 MiB，所以 16 个并发最坏情况约 32 MiB。

## 预加载策略

```bash
# 预加载指定模型
export LAYA_MODELS=english,chinese

# 关闭预加载（首次请求时才加载）
export LAYA_PRELOAD=0
```

## 超时配置

```bash
# 读请求体超时（秒）
export LAYA_BODY_READ_TIMEOUT=10

# 空闲卸载（秒，0 = 关闭）
export LAYA_IDLE_UNLOAD_SECONDS=0
```

## 日志

### 日志级别

```bash
export LAYA_LOG_LEVEL=warning
```

取值：`info`（默认）、`warning`、`error`。

### 日志文件

```
~/Library/Application Support/Laya/logs/
```

### 查看日志

```bash
# CLI
laya-ctl logs -n 100

# 跟随日志
laya-ctl logs -f
```

## 数据目录

所有可变数据都在：

```
~/Library/Application Support/Laya/
├── config.json          Admin 配置
├── settings.json        服务设置
├── logs/                日志
├── models/              模型缓存
├── cache/               运行时缓存
└── run/
    └── service.json     服务记录（PID、端口）
```

## 端口冲突

端口被占用时服务会报错，**不会静默换端口**：

```bash
# 查看谁占了端口
lsof -i :8000

# 改端口
curl -X POST http://127.0.0.1:8000/admin/config \
  -d '{"port": 8080}'
```

## 诊断

### 环境检测

```bash
laya-ctl doctor runtime
```

### Runtime 指纹

```bash
cat build/LayaSpike.app/Contents/Resources/Python/runtime-manifest.json
```

包含 CPython 版本、依赖清单、lockfile SHA256。

## 安全

### 访问令牌

开放局域网访问时必须配置：

```bash
export LAYA_API_KEY=your-secret-key
```

客户端请求时带上：

```bash
curl -H "Authorization: Bearer your-secret-key" \
  http://192.168.1.100:8000/v1/systemone
```

### 日志脱敏

日志里的凭据会被脱敏器打码（Bearer token、HF token）。