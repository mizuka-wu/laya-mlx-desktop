# 模型管理

管理已下载的模型。

## 查看已下载模型

在 Models 面板的"已下载模型"列表中查看。

每个模型显示：
- **模型 ID** - 模型名称
- **大小** - 模型文件大小
- **状态** - 完整 / 未下完 / 下坏了
- **已加载** - 是否已在服务中加载
- **默认** - 是否为默认模型

## 设为默认

点击模型右侧的"设为默认"，下次启动服务时会自动加载该模型。

### 通过 API

```bash
# 设置默认模型
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{"default_model": "mlx-community/Qwen2.5-7B-Instruct-4bit"}'
```

## 删除模型

点击模型右侧的"删除缓存"，释放磁盘空间。

### 通过 API

```bash
# 删除模型缓存
# 注意：目前 API 没有直接删除模型缓存的端点
# 需要手动删除缓存目录中的文件
rm -rf ~/Library/Application\ Support/Laya/models/<model-id>
```

## 打开缓存目录

点击"打开缓存目录"，在 Finder 中查看模型文件。

默认位置：
```
~/Library/Application Support/Laya/models/
```

可以在 Settings 中修改缓存目录。

## 模型状态

### 完整（ready）

模型文件完整，可以正常使用。

### 未下完（partial）

模型文件还在下载中，显示下载进度。

### 下坏了（truncated）

模型文件不完整，可能原因：
- 下载中断
- 磁盘空间不足
- 网络问题

解决方法：删除后重新下载。

## 加载模型

### 通过 UI

1. 确保服务正在运行
2. 在 Models 面板中点击"设为默认"
3. 重启服务

### 通过 API

```bash
# 服务启动时会自动加载默认模型
# 或者通过环境变量配置
export LAYA_MODELS=mlx-community/Qwen2.5-7B-Instruct-4bit
```

## 多模型管理

Laya 支持同时加载多个模型：

1. 在 Settings 中配置 `LAYA_MODELS` 环境变量
2. 用逗号分隔多个模型 ID
3. 重启服务

示例：
```bash
LAYA_MODELS=mlx-community/Qwen2.5-7B-Instruct-4bit,mlx-community/Llama-3.2-3B-Instruct-4bit
```

## 缓存目录配置

### 修改缓存目录

1. 打开 **Settings**
2. 找到"端口与目录"区域
3. 修改"模型缓存目录"
4. 保存

### 通过 API

```bash
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{"model_cache": "/path/to/custom/cache"}'
```

## 模型文件结构

下载后的模型文件结构：

```
models/
└── mlx-community--Qwen2.5-7B-Instruct-4bit/
    ├── refs/
    │   └── main
    ├── snapshots/
    │   └── <commit-hash>/
    │       ├── config.json
    │       ├── model.safetensors
    │       └── tokenizer.json
    └── blobs/
        └── <file-hash>
```

## 磁盘空间管理

### 查看占用

```bash
# 查看缓存目录大小
du -sh ~/Library/Application\ Support/Laya/models/
```

### 清理旧模型

1. 在 Models 面板中删除不需要的模型
2. 或手动删除缓存目录中的文件

### 移动缓存目录

如果系统盘空间不足，可以移动缓存目录到其他磁盘：

1. 在 Settings 中修改缓存目录
2. 移动现有模型文件到新目录
3. 重启服务

## 故障排查

### 模型无法加载

检查：
1. 模型文件是否完整
2. 磁盘空间是否充足
3. 模型 ID 是否正确
4. 日志中的错误信息

### 模型状态显示"下坏了"

解决方法：
1. 删除模型缓存
2. 重新下载
3. 检查网络连接

### 缓存目录权限问题

如果无法写入缓存目录：
1. 检查目录权限
2. 尝试修改为有权限的目录
3. 重启应用

## 下一步

- [服务管理](/guide/service-management) - 配置服务使用模型
- [配置](/guide/configuration) - 详细配置说明