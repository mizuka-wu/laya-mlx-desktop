# 模型下载

Laya 支持从 HuggingFace 和 ModelScope（魔搭）下载模型。

## 支持的模型平台

### HuggingFace

全球最大的模型托管平台，拥有最多的模型资源。

- 网址：https://huggingface.co/models
- 推荐使用 MLX 格式的模型
- 搜索 `mlx-community` 组织的模型

### ModelScope（魔搭）

中国的模型平台，国内访问更快。

- 网址：https://modelscope.cn/models
- 国内服务器，下载速度快
- 丰富的中文模型资源

## 下载模型

### 通过 UI 下载

1. 点击菜单栏的 Laya 图标
2. 选择 **Models**
3. 在"下载模型"区域：
   - 输入模型 ID
   - 选择下载源
   - 点击"下载"

### 模型 ID 格式

**HuggingFace:**
```
mlx-community/Qwen2.5-7B-Instruct-4bit
mlx-community/Llama-3.2-3B-Instruct-4bit
```

**ModelScope:**
```
qwen/Qwen2.5-7B-Instruct-GPTQ-Int4
qwen/Qwen2.5-7B-Instruct
```

### 通过 API 下载

```bash
# HuggingFace
curl -X POST http://127.0.0.1:8000/admin/download/hf \
  -H "Content-Type: application/json" \
  -d '{"repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit"}'

# ModelScope
curl -X POST http://127.0.0.1:8000/admin/download/ms \
  -H "Content-Type: application/json" \
  -d '{"repo_id": "qwen/Qwen2.5-7B-Instruct-GPTQ-Int4"}'
```

## 查看下载进度

下载任务会显示：

- **进度条** - 已完成的百分比
- **速度** - 当前下载速度（如 5.2 MB/s）
- **剩余时间** - 预计完成时间（如 1m 20s）
- **源** - HuggingFace 或 ModelScope

### 通过 API 查看

```bash
# 列出所有任务
curl http://127.0.0.1:8000/admin/download/tasks

# 查询单个任务
curl http://127.0.0.1:8000/admin/download/tasks/<task_id>
```

## 取消下载

### 通过 UI

点击任务右侧的"取消"按钮。

### 通过 API

```bash
curl -X POST http://127.0.0.1:8000/admin/download/cancel/<task_id>
```

## 配置镜像加速

### HuggingFace 镜像

如果在国内，访问 HuggingFace 可能较慢，可以配置镜像：

1. 打开 **Settings**
2. 找到"模型下载"区域
3. 在 **HuggingFace Endpoint** 填写：
   ```
   https://hf-mirror.com
   ```
4. 保存

### 常用镜像

| 平台 | 镜像地址 | 说明 |
|---|---|---|
| HuggingFace | `https://hf-mirror.com` | 国内常用镜像 |
| HuggingFace | `https://huggingface.co` | 官方地址（默认） |
| ModelScope | `https://modelscope.cn` | 官方地址（默认） |

### 通过 API 配置

```bash
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{
    "huggingface": {
      "endpoint": "https://hf-mirror.com",
      "token": ""
    }
  }'
```

## 模型管理

### 查看已下载模型

在 Models 面板的"已下载模型"列表中查看。

### 设为默认

点击模型右侧的"设为默认"，下次启动服务时会自动加载。

### 删除模型

点击模型右侧的"删除缓存"，释放磁盘空间。

### 打开缓存目录

点击"打开缓存目录"，在 Finder 中查看模型文件。

默认位置：
```
~/Library/Application Support/Laya/models/
```

## 推荐模型

### 7B 模型（推荐）

适合大多数场景，平衡性能和质量：

- `mlx-community/Qwen2.5-7B-Instruct-4bit` (~4 GB)
- `mlx-community/Llama-3.2-3B-Instruct-4bit` (~2 GB)

### 3B 模型（轻量）

适合资源有限的机器：

- `mlx-community/Phi-3-mini-4k-instruct-4bit` (~2 GB)
- `mlx-community/Qwen2.5-3B-Instruct-4bit` (~2 GB)

### 14B+ 模型（高质量）

需要更多内存（16GB+）：

- `mlx-community/Qwen2.5-14B-Instruct-4bit` (~8 GB)

## 故障排查

### 下载失败

检查：
1. 模型 ID 是否正确
2. 网络连接是否正常
3. 磁盘空间是否充足
4. 如果是私有模型，Token 是否有效

### 下载速度慢

尝试：
1. 切换到 ModelScope（国内更快）
2. 配置 HuggingFace 镜像
3. 检查网络连接
4. 避开高峰时段

### 进度不动

如果进度长时间不动：
1. 检查网络连接
2. 尝试取消后重新下载
3. 尝试切换下载源

## 高级用法

### 批量下载

目前需要通过 UI 或 API 逐个下载。

### 断点续传

HuggingFace 支持断点续传，中断后重新下载会自动从断点继续。

ModelScope 的断点续传支持取决于服务器。

### 私有模型

如果要下载私有模型：

1. 获取 Access Token
   - HuggingFace: https://huggingface.co/settings/tokens
   - ModelScope: https://modelscope.cn/my/myaccesstoken

2. 在 Settings 中配置 Token

3. 下载时会自动使用配置的 Token

## 下一步

- [模型管理](/guide/model-management) - 管理已下载的模型
- [服务管理](/guide/service-management) - 配置服务使用模型
- [配置](/guide/configuration) - 详细配置说明