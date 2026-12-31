# 快速开始

## 系统要求

- macOS 27 或更高版本
- Apple Silicon (M1/M2/M3/M4)
- 至少 8GB 内存（推荐 16GB+）
- 至少 10GB 可用磁盘空间

## 安装

### 1. 下载 DMG

从 [Releases](https://github.com/mizuka-wu/laya-mlx-desktop/releases) 下载最新的 DMG 文件。

### 2. 安装应用

1. 打开 DMG 文件
2. 将 `Laya.app` 拖到 `Applications` 文件夹
3.  ejected DMG

### 3. 首次启动

1. 在 Applications 中找到 Laya
2. 双击启动
3. 菜单栏会出现 Laya 图标

## 基本使用

### 启动服务

1. 点击菜单栏的 Laya 图标
2. 选择 "Start Service"
3. 等待服务启动（状态变为 "Running"）

### 下载模型

1. 点击菜单栏图标 → Models
2. 在"下载模型"区域输入模型 ID
3. 选择下载源（HuggingFace / ModelScope）
4. 点击"下载"

详细的使用说明请查看 [模型下载指南](/guide/model-download)。

### 配置服务

点击菜单栏图标 → Settings 可以配置：

- **服务** - 登录时启动、退出后保持运行、自动重启
- **网络** - 监听范围、访问令牌
- **端口与目录** - 端口号、模型缓存目录
- **模型下载** - 镜像端点、Token
- **日志** - 日志级别

## 验证安装

### 检查服务状态

```bash
# 检查服务是否运行
curl http://127.0.0.1:8000/health

# 应该返回：
# {"status":"ok","loaded":[],...}
```

### 测试推理

```bash
# 测试推理（需要先加载模型）
curl -X POST http://127.0.0.1:8000/v1/systemone \
  -H "Content-Type: application/json" \
  -d '{
    "state": "The customer requests a refund",
    "questions": {
      "department": {
        "type": "choice",
        "instructions": "Which team?",
        "criteria": ["billing", "technical"]
      }
    }
  }'
```

## 常见问题

### Q: 服务无法启动？

A: 检查：
1. 端口是否被占用（默认 8000）
2. 模型文件是否存在
3. 日志中的错误信息

### Q: 下载模型很慢？

A: 尝试：
1. 切换到 ModelScope（国内更快）
2. 配置 HuggingFace 镜像
3. 检查网络连接

### Q: 如何卸载？

A: 
1. 停止服务
2. 删除 `/Applications/Laya.app`
3. 删除 `~/Library/Application Support/Laya/`（可选，会删除模型和配置）

## 下一步

- [模型下载](/guide/model-download) - 下载和管理模型
- [服务管理](/guide/service-management) - 管理服务进程
- [配置](/guide/configuration) - 详细配置说明