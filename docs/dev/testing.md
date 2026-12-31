# 测试指南

## 测试分层

| 层 | 跑什么 | 什么时候 |
|---|---|---|
| 单元 | Swift 自检 target、Python 单元测试 | 每次改动 |
| 冒烟 | `run_spike.sh` 包内冒烟 | 构建后 |
| 集成 | `test_integration.sh`、端到端 | 发版前 |
| 性能 | `perf.sh` 门槛 | 发版 / 夜间构建 |

## Swift 自检

没有 XCTest target（CLT-only 机器上不可用），自检做成可执行 target：

```bash
cd apps/laya-mac
swift run ServiceCoreChecks
swift run LayaRuntimeChecks
```

失败时非 0 退出。

## Python 测试

```bash
# Admin 模块单元测试
cd packaging/runtime
python3 admin/test_download.py
```

## 冒烟测试

```bash
./packaging/scripts/run_spike.sh --model-root "$PWD/build/models"
```

验证：包内 import → Metal → 模型加载 → 推理 → HTTP → MCP。

## 集成测试

```bash
./test_integration.sh
```

验证：admin 模块存在 → Runtime 构建 → App 构建 → 服务启动 →
Admin API 健康 → 配置端点 → 任务端点。

## 性能门槛

```bash
# 快速验证脚本本身
./packaging/scripts/perf.sh --quick --model-root "$PWD/build/models"

# 全量门槛
./packaging/scripts/perf.sh --model-root "$PWD/build/models"

# 长时间运行（8 小时）
./packaging/scripts/perf.sh --model-root "$PWD/build/models" --soak 28800
```

门槛：冷启动、健康检查延迟、100 次推理、20 次重启、可选长跑。

## 必测环境矩阵

| 环境 | 说明 |
|---|---|
| macOS 27 + Apple Silicon | 主目标 |
| 干净机器安装 | DMG 挂载点安装后能跑 |
| 8 小时长跑 | 内存不涨、无泄漏 |
| Intel / 低版本 macOS | **不测**：产品不支持 |

详见 [docs/testing.md](https://github.com/mizuka-wu/laya-mlx-desktop/blob/main/docs/testing.md)。

## 手动测试清单

### 模型下载

- [ ] 从 HuggingFace 下载成功
- [ ] 从 ModelScope 下载成功（如已安装）
- [ ] 下载进度、速度、ETA 显示正确
- [ ] 取消下载生效
- [ ] 中断后重启，任务标记为"被中断"
- [ ] 镜像端点配置生效

### 服务管理

- [ ] 启动 / 停止 / 重启正常
- [ ] 端口冲突报错不换端口
- [ ] 健康检查正确
- [ ] 崩溃后自动重启（如启用）

### 菜单与命令

- [ ] 菜单栏状态实时更新
- [ ] `laya-ctl service start/status/stop` 正常
- [ ] `laya-ctl download` 正常
- [ ] `laya-ctl downloads` 列出任务