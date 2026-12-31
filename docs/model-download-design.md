# 模型下载功能设计

参考 [oMLX](https://github.com/jundot/omlx) 的实现，为 laya-mlx-desktop 添加模型下载功能。

## 目标

- 支持从 HuggingFace 和 ModelScope（魔搭）下载模型
- 支持可配置的端点（镜像地址）
- 支持下载进度、速度、ETA 显示
- 支持取消下载
- 支持任务持久化（重启后恢复）

## 架构

```
┌─────────────────────────────────────────────────────────┐
│                    LayaTray (Swift UI)                   │
│  ┌──────────────�  ┌──────────────┐  ┌──────────────┐  │
│  │  ModelsView  │  │SettingsView  │  │ DownloadView │  │
│  │  (列表+下载) │  │ (端点配置)   │  │  (进度详情)  │  │
│  └──────┬───────┘  └──────┬───────┘  └──────┬───────┘  │
└─────────┼─────────────────┼─────────────────┼───────────┘
          │                 │                 │
          ▼                 ▼                 ▼
┌─────────────────────────────────────────────────────────┐
│              ServiceCore (Swift)                         │
│  ┌────────────────────────────────────────────────────┐ │
│  │         ModelDownloadService                       │ │
│  │  - startDownload(repoId, source, endpoint)        │ │
│  │  - tasks: [DownloadTask]                          │ │
│  │  - cancel(taskId)                                 │ │
│  └────────────────────┬───────────────────────────────┘ │
└───────────────────────┼──────────────────────────────────┘
                        │ HTTP
                        ▼
┌─────────────────────────────────────────────────────────┐
│           laya-mlx-serve (Python)                        │
│  ┌────────────────────────────────────────────────────┐ │
│  │         Admin API (/admin/download/*)              │ │
│  │  POST /hf      - 发起 HF 下载                     │ │
│  │  POST /ms      - 发起魔搭下载                     │ │
│  │  GET  /tasks   - 查询任务列表                     │ │
│  │  POST /cancel  - 取消任务                         │ │
│  └────────────────────┬───────────────────────────────┘ │
│                       │                                 │
│  ┌────────────────────▼───────────────────────────────┐ │
│  │         model_downloader.py                        │ │
│  │  - HFDownloader (huggingface_hub)                 │ │
│  │  - MSDownloader (modelscope, 可选)                │ │
│  │  - DownloadTask 队列管理                          │ │
│  │  - 进度追踪 + 持久化                              │ │
│  └────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────┘
```

## API 设计

### 配置

存储在 `~/Library/Application Support/Laya/config.json`:

```json
{
  "huggingface": {
    "endpoint": "",           // 空=默认 https://huggingface.co
    "token": ""               // 可选，私有模型需要
  },
  "modelscope": {
    "endpoint": ""            // 空=默认 https://modelscope.cn
  },
  "default_source": "huggingface"  // 或 "modelscope"
}
```

### 下载 API

#### POST /admin/download/hf

发起 HuggingFace 下载。

**Request:**
```json
{
  "repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit",
  "files": ["model.safetensors", "config.json"],  // 可选，不填下载全部
  "token": "hf_xxx"  // 可选，覆盖配置
}
```

**Response:**
```json
{
  "task_id": "uuid",
  "status": "pending",
  "repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit",
  "source": "huggingface"
}
```

#### POST /admin/download/ms

发起 ModelScope 下载。

**Request:**
```json
{
  "model_id": "qwen/Qwen2.5-7B-Instruct-GPTQ-Int4",
  "files": ["model.safetensors"]  // 可选
}
```

**Response:** 同上，`source: "modelscope"`

#### GET /admin/download/tasks

查询所有下载任务。

**Response:**
```json
{
  "tasks": [
    {
      "task_id": "uuid",
      "repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit",
      "source": "huggingface",
      "status": "downloading",  // pending|downloading|completed|failed|cancelled
      "progress": 45.2,         // 百分比
      "total_size": 4200000000,
      "downloaded_size": 1900000000,
      "speed_bps": 52428800,    // bytes/sec
      "eta_seconds": 44,
      "error": "",
      "created_at": 1704067200.0,
      "started_at": 1704067201.0,
      "completed_at": null
    }
  ]
}
```

#### POST /admin/download/cancel/{task_id}

取消下载。

**Response:**
```json
{
  "task_id": "uuid",
  "status": "cancelled"
}
```

#### GET /admin/download/search?source=hf&q=qwen

搜索模型（可选功能，第一期可不做）。

## Python 实现

### 文件结构

```
packaging/runtime/
├── pyproject.toml          # 加 modelscope 可选依赖
└── admin/
    ├── __init__.py
    ├── routes.py           # FastAPI 路由
    ├── model_downloader.py # 下载核心逻辑
    └── settings.py         # 配置管理
```

### 依赖

```toml
[project.optional-dependencies]
modelscope = ["modelscope>=1.9.0"]  # 可选，不装时只有 HF
```

### 核心类

```python
# model_downloader.py

@dataclass
class DownloadTask:
    task_id: str
    repo_id: str
    source: str  # "huggingface" | "modelscope"
    status: DownloadStatus
    progress: float = 0.0
    total_size: int = 0
    downloaded_size: int = 0
    speed_bps: float = 0.0
    error: str = ""
    files: list[str] | None = None
    created_at: float = field(default_factory=time.time)
    started_at: float = 0.0
    completed_at: float = 0.0

class HFDownloader:
    """HuggingFace 下载器"""
    async def download(self, task: DownloadTask) -> None:
        from huggingface_hub import snapshot_download
        # 使用配置的 endpoint
        snapshot_download(
            task.repo_id,
            local_dir=cache_dir,
            endpoint=self.endpoint,
            token=self.token,
            allow_patterns=task.files,
        )

class MSDownloader:
    """ModelScope 下载器（可选依赖）"""
    async def download(self, task: DownloadTask) -> None:
        from modelscope import snapshot_download
        snapshot_download(
            task.model_id,
            local_dir=cache_dir,
            endpoint=self.endpoint,
            allow_patterns=task.files,
        )

class DownloadManager:
    """任务队列管理"""
    def __init__(self, config: Config):
        self.hf = HFDownloader(config.huggingface)
        self.ms = MSDownloader(config.modelscope) if MS_AVAILABLE else None
        self.tasks: dict[str, DownloadTask] = {}
    
    async def start_download(self, repo_id: str, source: str) -> DownloadTask:
        task = DownloadTask(task_id=str(uuid4()), repo_id=repo_id, source=source)
        self.tasks[task.task_id] = task
        asyncio.create_task(self._run_download(task))
        return task
    
    async def cancel(self, task_id: str) -> bool:
        # 设置取消标志
        pass
```

## Swift 实现

### ModelDownloadService

```swift
// ServiceCore/ModelDownloadService.swift

@MainActor
final class ModelDownloadService: ObservableObject {
    @Published private(set) var tasks: [DownloadTask] = []
    
    private let baseURL: URL
    private var pollTask: Task<Void, Never>?
    
    func startDownload(repoId: String, source: DownloadSource) async throws -> String {
        let endpoint = source == .huggingface ? "/admin/download/hf" : "/admin/download/ms"
        let body: [String: Any] = ["repo_id": repoId]
        // POST and return task_id
    }
    
    func cancel(taskId: String) async throws {
        // POST /admin/download/cancel/{taskId}
    }
    
    private func startPolling() {
        // 每 500ms 轮询 /admin/download/tasks
    }
}
```

### ModelsView 下载入口

```swift
// LayaTray/Models.swift

struct ModelsView: View {
    @StateObject private var downloadService: ModelDownloadService
    @State private var showDownloadSheet = false
    @State private var repoIdInput = ""
    @State private var selectedSource: DownloadSource = .huggingface
    
    var body: some View {
        VStack {
            // 现有模型列表
            
            // 下载按钮
            Button("下载模型") {
                showDownloadSheet = true
            }
            
            // 下载任务列表
            ForEach(downloadService.tasks) { task in
                DownloadTaskRow(task: task)
            }
        }
        .sheet(isPresented: $showDownloadSheet) {
            DownloadSheet(
                repoId: $repoIdInput,
                source: $selectedSource,
                onDownload: {
                    await downloadService.startDownload(
                        repoId: repoIdInput,
                        source: selectedSource
                    )
                }
            )
        }
    }
}
```

### Settings 端点配置

```swift
// LayaTray/Settings.swift

struct SettingsView: View {
    @State private var hfEndpoint = ""
    @State private var msEndpoint = ""
    @State private var hfToken = ""
    
    var body: some View {
        Form {
            Section("HuggingFace") {
                TextField("Endpoint (镜像地址)", text: $hfEndpoint)
                SecureField("Token", text: $hfToken)
            }
            Section("ModelScope (魔搭)") {
                TextField("Endpoint (镜像地址)", text: $msEndpoint)
            }
        }
        .onAppear { loadSettings() }
        .onDisappear { saveSettings() }
    }
}
```

## 实现顺序

1. **Python 侧**
   - [ ] 创建 `admin/` 模块结构
   - [ ] 实现 `DownloadTask` 数据类
   - [ ] 实现 `HFDownloader`
   - [ ] 实现 `MSDownloader`（可选依赖检测）
   - [ ] 实现 `DownloadManager` 队列
   - [ ] 添加 FastAPI 路由
   - [ ] 任务持久化（JSON 文件）

2. **Swift 侧**
   - [ ] `ModelDownloadService`
   - [ ] `ModelsView` 下载 UI
   - [ ] `SettingsView` 端点配置
   - [ ] 进度显示 + 取消按钮

3. **集成测试**
   - [ ] 本地测试 HF 下载
   - [ ] 本地测试魔搭下载
   - [ ] 测试镜像端点
   - [ ] 测试取消 + 恢复

## 参考

- oMLX `omlx/admin/hf_downloader.py`
- oMLX `omlx/admin/ms_downloader.py`
- oMLX `omlx/settings.py` (HuggingFaceSettings, ModelScopeSettings)