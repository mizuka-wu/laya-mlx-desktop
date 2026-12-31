# 模型下载功能实现总结

## 已完成

### Python 侧（packaging/runtime/admin/）

**文件结构：**
```
admin/
├── __init__.py           # 模块导出
├── settings.py           # 配置管理（endpoint、token、路径）
├── model_downloader.py   # 下载核心逻辑
├── routes.py             # FastAPI 路由
└── test_download.py      # 测试脚本
```

**核心功能：**

1. **配置管理（settings.py）**
   - `AdminConfig`: 全局配置
   - `HuggingFaceSettings`: endpoint（镜像地址）、token
   - `ModelScopeSettings`: endpoint（镜像地址）
   - 存储在 `~/Library/Application Support/Laya/config.json`

2. **下载核心（model_downloader.py）**
   - `DownloadTask`: 任务数据类（进度、速度、ETA、状态）
   - `HFDownloader`: HuggingFace 下载（huggingface_hub）
   - `MSDownloader`: ModelScope 下载（可选依赖）
   - `DownloadManager`: 任务队列、取消、持久化
   - 进度追踪：文件系统轮询 + 速度计算
   - 任务持久化：重启后恢复（标记为"被中断"）

3. **API 路由（routes.py）**
   - `POST /admin/download/hf` - 发起 HF 下载
   - `POST /admin/download/ms` - 发起魔搭下载
   - `GET /admin/download/tasks` - 查询任务列表
   - `GET /admin/download/tasks/{id}` - 查询单个任务
   - `POST /admin/download/cancel/{id}` - 取消下载
   - `GET /admin/config` - 读取配置
   - `POST /admin/config` - 更新配置
   - `GET /admin/health` - 健康检查

**依赖更新：**
- `pyproject.toml` 添加可选依赖 `modelscope>=1.9.0`
- 不装 modelscope 时只有 HuggingFace 下载

**测试结果：**
```bash
cd packaging/runtime && python3 admin/test_download.py
✅ All tests passed!
```

## 待完成

### Swift 侧

1. **ModelDownloadService**（ServiceCore）
   - 调 Python API
   - 任务列表管理
   - 轮询进度（500ms）

2. **ModelsView 下载 UI**（LayaTray）
   - 下载按钮 + 输入框
   - 源选择（HuggingFace / 魔搭）
   - 任务列表 + 进度条
   - 取消按钮

3. **Settings 端点配置**（LayaTray）
   - HF Endpoint 输入框
   - MS Endpoint 输入框
   - HF Token 输入框
   - 默认源选择

## 集成步骤

1. **构建 Runtime 时包含 admin 模块**
   - `build_runtime.sh` 复制 `admin/` 到 site-packages
   - 或者作为 laya-mlx 的扩展包安装

2. **挂载路由到 serve 应用**
   - 在 `laya_mlx.serve` 的 FastAPI app 上 `include_router(admin_router)`
   - 或者启动独立的 admin 服务

3. **Swift 侧调用**
   - 通过 HTTP 调 Python API
   - 或者通过 stdin/stdout 通信（如果不想走 HTTP）

## 参考

- 设计文档：`docs/model-download-design.md`
- oMLX 实现：`omlx/admin/hf_downloader.py`, `omlx/admin/ms_downloader.py`