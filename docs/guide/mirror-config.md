# 镜像配置

国内访问 HuggingFace 可能较慢，可以配置镜像加速。

## HuggingFace 镜像

### 通过 UI

1. 打开 **Settings**
2. 找到"模型下载"区域
3. 在 **HuggingFace Endpoint** 填写镜像地址
4. 保存

### 通过 API

```bash
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{
    "huggingface": {
      "endpoint": "https://hf-mirror.com"
    }
  }'
```

### 常用镜像

| 镜像 | 地址 | 说明 |
|---|---|---|
| hf-mirror | `https://hf-mirror.com` | 国内常用，稳定 |
| 官方 | `https://huggingface.co` | 默认，海外直连 |

## ModelScope

ModelScope 默认使用国内服务器（`https://modelscope.cn`），通常不需要配置。

如需自定义：

```bash
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{
    "modelscope": {
      "endpoint": "https://modelscope.cn"
    }
  }'
```

## 镜像的工作原理

Admin API 下载时会把配置的 endpoint 传给 SDK：

- **HuggingFace**：`huggingface_hub.snapshot_download(endpoint=...)`
- **ModelScope**：`modelscope.snapshot_download(...)`（通过 `MODELSCOPE_DOMAIN` 环境变量或 API）

镜像会做 301/308 重定向时，系统会自动解析到最终地址，避免下载失败。

## 切换默认下载源

如果国内网络下 ModelScope 更稳定，可以把它设为默认：

```bash
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{"default_source": "modelscope"}'
```

之后在 UI 里下载时，默认选中的就是 ModelScope。

## 验证镜像配置

```bash
# 查看当前配置
curl http://127.0.0.1:8000/admin/config

# 确认 endpoint 已生效
```

## 注意事项

- 某些镜像可能有速率限制
- 镜像同步可能有延迟（新模型可能还没同步）
- 私有模型需要配合 Token 使用
- 如果镜像不可用，可以清空 endpoint 回退到官方地址