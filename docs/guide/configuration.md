# 基本配置

配置存储在 `~/Library/Application Support/Laya/config.json`。

## 配置方式

### 通过 UI

点击菜单栏图标 → **Settings**，可以配置：

- **服务** - 登录时启动、退出后保持运行、自动重启
- **网络** - 监听范围、访问令牌
- **端口与目录** - 端口号、模型缓存目录
- **模型下载** - 镜像端点、Token
- **日志** - 日志级别

### 通过 API

```bash
# 读取配置
curl http://127.0.0.1:8000/admin/config

# 更新配置
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{"default_source": "modelscope"}'
```

## 配置文件结构

```json
{
  "huggingface": {
    "endpoint": "",
    "token": ""
  },
  "modelscope": {
    "endpoint": ""
  },
  "default_source": "huggingface",
  "model_cache": ""
}
```

| 字段 | 说明 |
|---|---|
| `huggingface.endpoint` | HuggingFace 镜像地址，空 = 官方 |
| `huggingface.token` | HF 访问令牌（私有模型） |
| `modelscope.endpoint` | ModelScope 镜像地址，空 = 官方 |
| `default_source` | 默认下载源：`huggingface` 或 `modelscope` |
| `model_cache` | 模型缓存目录，空 = 默认位置 |

## 服务设置

服务设置存储在 `~/Library/Application Support/Laya/settings.json`：

| 设置 | 说明 |
|---|---|
| `port` | 服务端口（默认 8000） |
| `networkScope` | `localOnly`（127.0.0.1）或 `openToLAN`（0.0.0.0） |
| `apiKey` | 访问令牌 |
| `modelCache` | 模型缓存目录 |
| `launchAtLogin` | 登录时启动 |
| `keepRunningOnQuit` | 退出 Tray 后服务继续运行 |
| `autoRestart` | 服务掉了自动重启 |
| `logLevel` | 日志级别：info / warning / error |

## 环境变量

服务启动时也可以读取环境变量（优先级低于 settings.json）：

| 变量 | 说明 |
|---|---|
| `LAYA_HOST` | 绑定地址（默认 127.0.0.1） |
| `LAYA_PORT` | 端口（默认 8000） |
| `LAYA_MODELS` | 预加载的模型（逗号分隔） |
| `LAYA_PRELOAD` | 是否预加载（1/0） |
| `LAYA_API_KEY` | 访问令牌 |
| `LAYA_DEVICE` | 推理设备 |
| `LAYA_MAX_CONCURRENT` | 最大并发（默认 16） |

## 重置配置

删除配置文件即可恢复默认：

```bash
rm ~/Library/Application\ Support/Laya/config.json
rm ~/Library/Application\ Support/Laya/settings.json
```

重启应用后会重新生成默认配置。