# 模型下载功能集成指南

## 已完成的工作

### 1. Python 侧（packaging/runtime/admin/）

**文件：**
- `admin/__init__.py` - 模块导出
- `admin/settings.py` - 配置管理
- `admin/model_downloader.py` - 下载核心逻辑
- `admin/routes.py` - FastAPI 路由
- `admin/serve_integration.py` - serve 集成（monkey-patch）
- `admin/test_download.py` - 测试脚本

**功能：**
- HuggingFace + ModelScope 下载（可选依赖）
- 可配置镜像端点
- 任务队列、进度追踪、取消
- 任务持久化

### 2. Swift 侧

**文件：**
- `ServiceCore/ModelDownloadService.swift` - 下载服务
- `LayaTray/Models.swift` - 下载 UI（已更新）
- `LayaTray/Settings.swift` - 端点配置（已更新）

**功能：**
- 调 Python admin API
- 下载输入框、源选择、任务列表
- 进度条、速度、ETA 显示
- 取消按钮

### 3. 构建集成

**已更新：**
- `packaging/scripts/build_runtime.sh` - 复制 admin 模块到 site-packages
- `packaging/scripts/build_app.sh` - 使用 laya-serve-with-admin 包装器
- `packaging/scripts/laya-serve-with-admin` - 启动包装器（自动挂载 admin 路由）

## 集成步骤

### 步骤 1：构建 Runtime

```bash
./packaging/scripts/build_runtime.sh
```

这会：
1. 构建 Python Runtime
2. 安装依赖层
3. **复制 admin 模块到 site-packages**（新增）

### 步骤 2：构建 App

```bash
./packaging/scripts/build_app.sh
```

这会：
1. 组装 .app 容器
2. 复制 Runtime 到 Resources
3. **使用 laya-serve-with-admin 包装器**（新增）
4. 创建 Info.plist 和启动脚本

### 步骤 3：测试

#### 3.1 测试 Python 侧

```bash
cd packaging/runtime
python3 admin/test_download.py
```

预期输出：
```
=== Test: Config ===
...
✅ All tests passed!
```

#### 3.2 测试启动服务

```bash
# 启动服务（带 admin API）
./build/LayaSpike.app/Contents/Resources/bin/laya-serve &

# 测试 admin health
curl http://127.0.0.1:8000/admin/health

# 预期输出：
# {"status":"ok","modelscope_available":false}
```

#### 3.3 测试下载 API

```bash
# 发起下载
curl -X POST http://127.0.0.1:8000/admin/download/hf \
  -H "Content-Type: application/json" \
  -d '{"repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit"}'

# 查询任务
curl http://127.0.0.1:8000/admin/download/tasks

# 取消任务（用返回的 task_id）
curl -X POST http://127.0.0.1:8000/admin/download/cancel/<task_id>
```

#### 3.4 测试 Swift UI

1. 打开 `build/LayaSpike.app`
2. 点击菜单栏图标 → Models
3. 看到下载输入框和源选择
4. 输入模型 ID，点下载
5. 观察任务列表和进度

## 验证清单

- [ ] `build_runtime.sh` 成功复制 admin 模块
- [ ] `build_app.sh` 成功创建 laya-serve-with-admin
- [ ] 服务启动时日志显示 "Admin API routes mounted at /admin/*"
- [ ] `curl http://127.0.0.1:8000/admin/health` 返回 200
- [ ] 发起下载任务成功
- [ ] 查询任务列表成功
- [ ] 取消任务成功
- [ ] Swift UI 显示下载任务
- [ ] 进度条更新
- [ ] 速度显示正确
- [ ] ETA 显示正确

## 故障排查

### 问题：Admin 路由没有挂载

**检查：**
```bash
# 查看服务启动日志
tail -f /tmp/laya-serve.log

# 应该看到：
# Admin API routes mounted at /admin/*
```

**修复：**
确保 `laya-serve-with-admin` 存在且可执行：
```bash
ls -l build/LayaSpike.app/Contents/Resources/bin/laya-serve-with-admin
chmod +x build/LayaSpike.app/Contents/Resources/bin/laya-serve-with-admin
```

### 问题：Import error: No module named 'admin'

**检查：**
```bash
# 查看 site-packages 里有没有 admin
ls build/runtime/layers/service/lib/python3.13/site-packages/admin/
```

**修复：**
重新运行 `build_runtime.sh`，确保 admin 模块被复制。

### 问题：ModelScope 不可用

**检查：**
```bash
curl http://127.0.0.1:8000/admin/health
# 查看 modelscope_available 字段
```

**修复：**
如果需要 ModelScope 支持：
```bash
cd packaging/runtime
uv pip install modelscope>=1.9.0
```

然后重新构建 Runtime。

## 下一步

1. **在 TrayApplication 中初始化 ModelDownloadService**
   ```swift
   let baseURL = URL(string: "http://127.0.0.1:\(settings.port)")!
   let downloadService = ModelDownloadService(baseURL: baseURL)
   let modelsModel = ModelsModel(state: state, downloadService: downloadService)
   ```

2. **测试端到端流程**
   - 从 UI 发起下载
   - 观察进度
   - 完成后在缓存列表里看到模型

3. **测试镜像端点**
   - 在 Settings 里配置 hf-mirror.com
   - 测试从镜像下载

4. **测试 ModelScope（可选）**
   - 安装 modelscope 依赖
   - 测试从魔搭下载