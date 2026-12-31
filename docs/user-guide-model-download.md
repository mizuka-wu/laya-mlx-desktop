# 模型下载用户指南

本文面向最终用户，介绍如何使用 Laya 的模型下载功能。

## 概述

Laya 支持从两个平台下载模型：
- **HuggingFace** - 全球最大的模型托管平台（默认）
- **ModelScope（魔搭）** - 中国的模型平台，国内访问更快

下载功能支持：
- 实时进度显示
- 下载速度统计
- 剩余时间估算
- 取消下载
- 配置镜像加速

## 开始使用

### 1. 打开模型面板

点击菜单栏的 Laya 图标，选择 **Models**。

### 2. 下载模型

在"下载模型"区域：

1. **输入模型 ID**
   - HuggingFace 格式：`mlx-community/Qwen2.5-7B-Instruct-4bit`
   - ModelScope 格式：`qwen/Qwen2.5-7B-Instruct-GPTQ-Int4`

2. **选择下载源**
   - 默认使用 HuggingFace
   - 如果网络访问 HuggingFace 慢，可以切换到 ModelScope

3. **点击"下载"按钮**

下载开始后，你会在"下载任务"区域看到进度。

### 3. 查看下载进度

每个任务显示：
- **模型 ID** - 你要下载的模型
- **进度条** - 已完成的百分比
- **速度** - 当前下载速度（如 5.2 MB/s）
- **剩余时间** - 预计完成时间（如 1m 20s）
- **源** - HuggingFace 或 ModelScope

### 4. 取消下载

如果不想继续下载，点击任务右侧的"取消"按钮。

## 配置镜像加速

如果你在国内，访问 HuggingFace 可能比较慢。可以配置镜像加速：

### 配置 HuggingFace 镜像

1. 打开 **Settings**（设置）
2. 找到"模型下载"区域
3. 在 **HuggingFace Endpoint** 填写镜像地址：
   ```
   https://hf-mirror.com
   ```
4. 点击"保存"

### 配置 ModelScope

ModelScope 默认使用国内服务器，通常不需要配置镜像。如果需要：

1. 在 **ModelScope Endpoint** 填写自定义地址
2. 留空则使用默认地址 `https://modelscope.cn`

### 常用镜像

| 平台 | 镜像地址 | 说明 |
|---|---|---|
| HuggingFace | `https://hf-mirror.com` | 国内常用镜像 |
| HuggingFace | `https://huggingface.co` | 官方地址（默认） |
| ModelScope | `https://modelscope.cn` | 官方地址（默认） |

## 查找模型

### HuggingFace

访问 https://huggingface.co/models 搜索模型。

推荐使用 MLX 格式的模型：
- 搜索 `mlx-community` 组织的模型
- 或搜索带有 `mlx` 标签的模型

例如：
- `mlx-community/Qwen2.5-7B-Instruct-4bit`
- `mlx-community/Llama-3.2-3B-Instruct-4bit`

### ModelScope

访问 https://modelscope.cn/models 搜索模型。

例如：
- `qwen/Qwen2.5-7B-Instruct-GPTQ-Int4`
- `qwen/Qwen2.5-7B-Instruct`

## 下载完成后

下载完成后，模型会出现在"已下载模型"列表中。你可以：

- **设为默认** - 下次启动服务时自动加载
- **删除缓存** - 释放磁盘空间
- **打开缓存目录** - 在 Finder 中查看模型文件

## 常见问题

### Q: 下载很慢怎么办？

A: 尝试以下方法：
1. 切换到 ModelScope（国内更快）
2. 配置 HuggingFace 镜像（见上文）
3. 检查网络连接

### Q: 下载中断了怎么办？

A: 重新发起下载即可。系统会自动从断点继续（如果服务器支持）。

### Q: 如何知道模型 ID？

A: 
- HuggingFace：模型页面的仓库名，如 `mlx-community/Qwen2.5-7B-Instruct-4bit`
- ModelScope：模型页面的模型名，如 `qwen/Qwen2.5-7B-Instruct-GPTQ-Int4`

### Q: 可以同时下载多个模型吗？

A: 可以。系统支持多任务并发下载。

### Q: 下载需要多少空间？

A: 取决于模型大小。例如：
- 7B 4-bit 量化：约 4 GB
- 7B 完整精度：约 14 GB
- 3B 4-bit 量化：约 2 GB

下载前会显示总大小。

### Q: ModelScope 不可用？

A: ModelScope 是可选依赖。如果不可用，你仍然可以使用 HuggingFace 下载。
如需启用 ModelScope，请联系开发者安装 `modelscope` 包。

### Q: 如何配置 HuggingFace Token？

A: 如果你要下载私有模型：
1. 访问 https://huggingface.co/settings/tokens
2. 创建 Access Token
3. 在 Settings → HuggingFace Token 中粘贴

### Q: 下载的文件存在哪里？

A: 默认位置：
```
~/Library/Application Support/Laya/models/
```

你可以在 Settings 中修改缓存目录。

## 故障排查

### 下载失败

如果下载失败，检查：
1. 模型 ID 是否正确
2. 网络连接是否正常
3. 磁盘空间是否充足
4. 如果是私有模型，Token 是否有效

### 进度不动

如果进度长时间不动：
1. 检查网络连接
2. 尝试取消后重新下载
3. 尝试切换下载源

### 取消后仍在下载

点击"取消"后，系统会停止下载。如果模型是 ModelScope 的，可能需要等待当前块完成。

## 高级用法

### 使用 API

你也可以通过 API 控制下载：

```bash
# 发起下载
curl -X POST http://127.0.0.1:8000/admin/download/hf \
  -H "Content-Type: application/json" \
  -d '{"repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit"}'

# 查看任务
curl http://127.0.0.1:8000/admin/download/tasks

# 取消任务
curl -X POST http://127.0.0.1:8000/admin/download/cancel/<task_id>
```

### 批量下载

目前需要通过 UI 或 API 逐个下载。批量下载功能在后续版本中可能支持。

## 反馈

如果你遇到问题或有建议，请在 GitHub 上提 issue：
https://github.com/mizuka-wu/laya-mlx-desktop/issues