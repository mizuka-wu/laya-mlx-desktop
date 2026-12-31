# API contract 与版本策略

对应 [issue #16](https://github.com/mizuka-wu/laya-mlx-desktop/issues/16)。
核对时间：2026-12-30，对象是打进 `LayaSpike.app` 的那份 `laya_mlx`（发行版本
0.13.0，上游行为基线 v0.6.0，见 [baseline.md](baseline.md)）。

结论先说：**上游没有版本协商机制**。没有 `/v1/models`，没有 `X-Laya-*` 或
`X-Api-Version` 之类的头，也没有 capability 探测。`/v1` 只是路径前缀，不是协商
出来的版本。MCP 的 `laya_status` 会顺带把包版本报出来，但那是给人看的诊断，
不是给机器判定的协议。所以桌面端不能"先探测服务版本再决定怎么调"，只能
**绑定构建**：Tray 与它一起打包的那份 `laya_mlx` 是同一个产物，换服务版本 =
换整个 `.app`。

## 1. HTTP 表面

八条路径：四条由 `laya_mlx/serve.py` 注册，四条由 `admin/routes.py` 注册（模型下载功能）。

### 推理 API（laya_mlx/serve.py）

| 路径 | 方法 | 用途 | 要不要凭据 |
|---|---|---|---|
| `/health` | GET | 存活 + 模型状态 | 不要（见 §3） |
| `/v1/route` | POST | 路由决策 | 要 |
| `/v1/systemone` | POST | 一次推理 | 要 |
| `/v1/systemone/batch` | POST | 批量推理 | 要 |

### Admin API（admin/routes.py，模型下载）

| 路径 | 方法 | 用途 | 要不要凭据 |
|---|---|---|---|
| `/admin/health` | GET | Admin API 健康检查 | 不要 |
| `/admin/config` | GET/POST | 读取/更新配置（endpoint、token） | 不要 |
| `/admin/download/hf` | POST | 发起 HuggingFace 下载 | 不要 |
| `/admin/download/ms` | POST | 发起 ModelScope 下载 | 不要 |
| `/admin/download/tasks` | GET | 列出所有下载任务 | 不要 |
| `/admin/download/tasks/{id}` | GET | 查询单个任务 | 不要 |
| `/admin/download/cancel/{id}` | POST | 取消下载 | 不要 |

**桌面端只消费 `/health`。** 其余三条是给调用方（客户端、自动化脚本）用的，
Tray 不代理、不改写、不重试。这一条是刻意的：桌面端一旦开始"顺手包一层推理
API"，推理行为的兼容责任就落到桌面端头上了。

### `/health`

```text
{"status":"ok","loaded":["laya"],"revisions":{"laya":"<sha>"},"device":"metal",
 "device_is_preference":false,"checkpoint_devices":{"laya":"metal"},"cpu_fallbacks":{}}
```

| 键 | 含义 | 桌面端怎么用 |
|---|---|---|
| `status` | 恒为 `ok` | 只用来区分"活着"与"活着但看不出来" |
| `loaded` | 常驻内存的 checkpoint 名 | `ServiceStatus.loaded`，模型面板按名字标"已加载" |
| `device` | 实际算力的位置 | 与 `device_is_preference` 一起看 |
| `device_is_preference` | true = 上面那个只是配置偏好 | 没有 resident checkpoint 时它是 true |
| `revisions` / `checkpoint_devices` / `cpu_fallbacks` | 明细 | 现在不消费；JSON 解码忽略未知键 |

`loaded` 这个键**可能整个不存在**，这与"存在但是空数组"是两件事：前者是看不出来，
后者是确定没加载。`HealthProbe` 里 `hasLoadedField` 存在的理由就是这个，别把它
当成冗余字段删掉。

## 2. 错误语义

| 码 | 什么时候 | 桌面端怎么处理 |
|---|---|---|
| 400 | 请求体形状不对（不是对象、缺 `questions`、`state` 不可 JSON 序列化、落单代理字符） | 不重试：重试不会改变结果 |
| 401 | 配了 `LAYA_API_KEY` 且凭据不对 | 提示"凭据不对"，不是"服务掉了" |
| 408 | 读请求体超时（`LAYA_BODY_READ_TIMEOUT`） | 记一条警告 |
| 413 | 超了 `MAX_QUESTIONS`(64)、`MAX_STATE_CHARS`(50000)、`MAX_BODY_BYTES`(2 MiB) | 不重试 |
| 422 | 字段校验（`batch_size`、`explain`、语言码等） | 不重试 |
| 500 | `routing failed` | 记错误；按重启策略判断要不要重启 |
| 503 | admission 槽位满了，带 `Retry-After: 1` | **不算服务掉了**，见下 |

两条与桌面端判定直接相关：

- **503 不是故障。** 单 worker 池上 `/health` 会被一个大请求挤到排队，`/health`
  本身不占 admission 槽位，但 503 只说明并发满了。`HealthProbe` 把它单独建成
  `HealthOutcome.busy`，连续 3 次探不到才算故障。
- **401 在 `/health` 上不会出现。** 配了 `LAYA_API_KEY` 时 `/health` 回
  `{"status":"ok"}`（`LIVENESS_ONLY`）而不是 401：存活探测要能被任何探针调用。
  所以"没拿到 `loaded`"不等于"没权限"，更不等于"模型没加载"。

## 3. 为什么 `/health` 不带凭据也回东西

上游刻意留的口子：所有既有的探针（compose 的 healthcheck、Docker 的
`HEALTHCHECK`、k8s 的 liveness probe）都不带凭据读它。所以锁定部署里放开的是
"活着"这一格，不放开的是下面那几格——常驻 checkpoint 名、revision SHA、设备状态、
以及每个 checkpoint 上一次的 CPU 回退原因，这些会**引用宿主机硬件**。无凭据的
调用方只拿得到 `status`。

桌面端因此不能把"读不到 `loaded`"当成错误：那可能只是配了 `LAYA_API_KEY`。

## 4. MCP 表面

`laya_mlx/mcp/server.py` 注册 10 个工具，与 HTTP 是一对多的镜像：

| MCP 工具 | 对应 HTTP |
|---|---|
| `laya_status` | `/health`（同一套键：`device`、`device_is_preference`；另外多报 torch CUDA 可用性与包版本） |
| `laya_route`、`laya_route_batch` | `/v1/route` |
| `laya_predict` | `/v1/systemone` |
| `laya_predict_batch` | `/v1/systemone/batch` |
| `laya_predict_long`、`laya_shortlist`、`laya_tournament`、`laya_decide`、`laya_preset` | 只有 MCP 侧有 |

`laya_predict_long` 不是 `/v1/systemone` 的别名：它把放不进一个窗口的 state 按
重叠窗口扫一遍再按题聚合（noul 取最强窗口，choice/score 取最自信窗口）。
`laya_predict` 只读第一个窗口，所以"长文本"这件事在两个表面上的答案不一样，
别把它当成同一条路径的两种写法。

`laya_status` 与 `/health` 共用同样的三个键，**这是刻意的**：源码注释里写着
"Same convention, and the same three keys, as `laya_status` over MCP"。改任何一边
的键名都要另一边一起改，否则 MCP 客户端与 HTTP 客户端会读到不同的事实。

MCP 走 stdio（`python -m laya_mlx.mcp.server`），没有端口，因此没有"端口冲突"
那一类失败；`run_spike.sh` 里对它的检查是一次 `initialize` 握手。

## 5. 版本策略

- **不做运行时探测。** 没有可探测的版本，任何"先问服务是什么版本再决定怎么调"
  的写法都是凭空的。
- **一次构建 = 一份指纹。** `build_runtime.sh` 写 `runtime-manifest.json`，里面有
  CPython 版本与 ABI、目标 macOS 档、`lockfile_sha256` 与依赖清单；`build_app.sh`
  把它复制进 `.app`。要知道"这个包里的服务是什么"，读这份指纹，不要问服务。
- **升级服务 = 换整包。** 桌面端与 Python 侧没有跨版本兼容义务：不承诺新版
  Tray 能连旧服务，反之亦然。
- **加字段可以，改语义要走 issue。** JSON 解码忽略未知键，所以服务侧加字段
  不会弄坏桌面端；改一个已有键的含义（比如让 `device` 表示别的东西）会，而且
  编译与自检都不会报错。

## 6. Admin API（模型下载）

Admin API 由 `admin/routes.py` 提供，通过 monkey-patch 挂载到 `laya_mlx.serve` 的
FastAPI app 上。设计目标是让桌面端能够管理模型下载，而不修改上游代码。

### 配置管理

```bash
# 读取配置
curl http://127.0.0.1:8000/admin/config

# 更新配置
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{
    "huggingface": {"endpoint": "https://hf-mirror.com", "token": ""},
    "modelscope": {"endpoint": ""},
    "default_source": "huggingface"
  }'
```

配置存储在 `~/Library/Application Support/Laya/config.json`。

### 下载任务

```bash
# 发起 HuggingFace 下载
curl -X POST http://127.0.0.1:8000/admin/download/hf \
  -H "Content-Type: application/json" \
  -d '{"repo_id": "mlx-community/Qwen2.5-7B-Instruct-4bit"}'

# 发起 ModelScope 下载
curl -X POST http://127.0.0.1:8000/admin/download/ms \
  -H "Content-Type: application/json" \
  -d '{"repo_id": "qwen/Qwen2.5-7B-Instruct-GPTQ-Int4"}'

# 列出所有任务
curl http://127.0.0.1:8000/admin/download/tasks

# 查询单个任务
curl http://127.0.0.1:8000/admin/download/tasks/<task_id>

# 取消任务
curl -X POST http://127.0.0.1:8000/admin/download/cancel/<task_id>
```

### 任务状态

每个任务包含：
- `task_id`: UUID
- `repo_id`: 模型仓库 ID
- `source`: "huggingface" | "modelscope"
- `status`: "pending" | "downloading" | "completed" | "failed" | "cancelled"
- `progress`: 0-100
- `total_size`: 总字节数
- `downloaded_size`: 已下载字节数
- `speed_bps`: 字节/秒
- `eta_seconds`: 剩余时间（秒）
- `error`: 错误信息（失败时）

### 健康检查

```bash
curl http://127.0.0.1:8000/admin/health
# {"status":"ok","modelscope_available":false}
```

`modelscope_available` 表示 ModelScope SDK 是否已安装。

### 设计决策

1. **不修改上游代码**：通过 monkey-patch 挂载路由，保持与 laya-mlx 上游的兼容性。
2. **无鉴权**：Admin API 默认只在 localhost 可用，不需要凭据（与 `/health` 一致）。
3. **任务持久化**：下载任务存储在 `<cache>/.download_tasks.json`，重启后未完成的任务标记为"被中断"。
4. **ModelScope 可选**：不装 `modelscope` 包时，只有 HuggingFace 下载可用，API 返回 501。

### 参考实现

- oMLX: `omlx/admin/hf_downloader.py`, `omlx/admin/ms_downloader.py`
- 设计文档: `docs/model-download-design.md`
- 集成指南: `docs/integration-guide.md`

## 7. 改这里之前

- 想给 `/health` 加鉴权：先看 §3，再看 `HealthProbe.modelState` 为什么存在。
- 想让 Tray 代理推理请求：先想清楚为什么不让调用方直连；这条路径的代价写在
  上面第一节的最后一句。
- 想加 `/v1/models` 之类的探测端点：那是**新增上游 API**，不是桌面端的本地
  改动，要先回 laya-mlx 仓库谈。
- 想改 Admin API：先看 `docs/model-download-design.md`，理解为什么用 monkey-patch
  而不是直接修改 `laya_mlx/serve.py`。
