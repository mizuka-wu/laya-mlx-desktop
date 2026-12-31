# Swift 侧实现总结

## 已完成

### 1. ModelDownloadService（ServiceCore）

**文件：** `apps/laya-mac/Sources/ServiceCore/ModelDownloadService.swift`

**功能：**
- Actor 封装，线程安全
- 调 Python admin API（HTTP）
- 任务管理：启动、取消、列表、查询
- 自动轮询：有任务时每 500ms 刷新进度
- 配置读写：endpoint、token、默认源

**API：**
```swift
let service = ModelDownloadService(baseURL: URL(string: "http://127.0.0.1:8000")!)

// 启动下载
let task = try await service.startDownload(
    repoId: "mlx-community/Qwen2.5-7B-Instruct-4bit",
    source: .huggingface
)

// 取消下载
try await service.cancel(taskId: task.id)

// 列出任务
let tasks = try await service.listTasks()

// 配置
let config = try await service.getConfig()
try await service.updateConfig(newConfig)
```

### 2. ModelsView 下载 UI（LayaTray）

**文件：** `apps/laya-mac/Sources/LayaTray/Models.swift`

**新增功能：**
- 下载输入框：模型 ID + 源选择（HuggingFace / ModelScope）
- 下载按钮
- 任务列表：显示进度、速度、ETA
- 取消按钮
- 自动刷新：每 2s 刷新任务状态

**UI 结构：**
```
┌─────────────────────────────────────┐
│ 缓存  /path/to/cache                │
│ [刷新] [打开缓存目录]               │
├─────────────────────────────────────┤
│ 已加载模型列表                      │
│ ...                                 │
├─────────────────────────────────────┤
│ 下载模型                            │
│ [模型 ID________] [源▼] [下载]     │
│                                     │
│ 下载任务                            │
│ ┌─────────────────────────────────┐ │
│ │ mlx-community/Qwen2.5-7B...     │ │
│ │ [████████░░] 45%  5.2MB/s  1m20s│ │
│ │ huggingface            [取消]   │ │
│ └─────────────────────────────────┘ │
└─────────────────────────────────────┘
```

**新增类：**
- `ModelsModel.downloadTasks`: 任务列表
- `ModelsModel.startDownload()`: 启动下载
- `ModelsModel.cancelDownload()`: 取消下载
- `ModelsModel.refreshDownloads()`: 刷新任务
- `DownloadTaskRow`: 单行任务视图

### 3. Settings 端点配置（LayaTray）

**文件：** `apps/laya-mac/Sources/LayaTray/Settings.swift`

**新增字段：**
- `hfEndpoint`: HuggingFace 镜像地址
- `hfToken`: HuggingFace Token
- `msEndpoint`: ModelScope 镜像地址

**UI：**
```
模型下载
─────────────────────────────────────
HuggingFace Endpoint（镜像地址，留空用默认）
[________________________________]

HuggingFace Token（可选）
[________________________________]

ModelScope Endpoint（镜像地址，留空用默认）
[________________________________]
```

## 集成步骤

### 1. 在 TrayApplication 中初始化 ModelDownloadService

```swift
// TrayApplication.swift
let baseURL = URL(string: "http://127.0.0.1:\(settings.port)")!
let downloadService = ModelDownloadService(baseURL: baseURL)
let modelsModel = ModelsModel(state: state, downloadService: downloadService)
```

### 2. 挂载 Python admin 路由

在 `laya_mlx.serve` 的 FastAPI app 上：

```python
from admin.routes import router as admin_router
app.include_router(admin_router)
```

### 3. 构建 Runtime 时包含 admin 模块

`build_runtime.sh` 需要复制 `packaging/runtime/admin/` 到 site-packages：

```bash
# 在 build_runtime.sh 里加
cp -r packaging/runtime/admin "$LAYA_SITE/admin"
```

## 测试

### Python 侧测试

```bash
cd packaging/runtime
python3 admin/test_download.py
```

### Swift 侧编译测试

```bash
cd apps/laya-mac
swift build
```

### 集成测试

1. 启动服务：`laya-mlx-serve`
2. 打开 Tray → Models 面板
3. 输入模型 ID，选源，点下载
4. 观察进度条、速度、ETA
5. 测试取消功能
6. 在 Settings 里改 endpoint，测试镜像下载

## 参考

- Python 实现：`packaging/runtime/admin/`
- 设计文档：`docs/model-download-design.md`
- 实现总结：`docs/model-download-implementation.md`