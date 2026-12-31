# 贡献指南

## 欢迎贡献

感谢你对 Laya MLX Desktop 的关注！无论是 bug 报告、功能建议还是代码贡献，
都非常欢迎。

## 开始之前

1. Fork 仓库
2. 克隆你的 fork
3. 创建分支：`git checkout -b feature/my-feature`

## 开发环境

```bash
# 安装依赖
brew install uv
npm install

# 构建 Runtime
./packaging/scripts/build_runtime.sh

# 构建 App
./packaging/scripts/build_app.sh

# 运行测试
cd apps/laya-mac && swift build
./test_integration.sh
```

## 代码规范

### Swift

- 遵循项目现有风格：注释写"为什么"，不写"是什么"
- 公共 API 加文档注释
- 错误处理：宁可报错也不静默吞掉

### Python

- 遵循上游 laya-mlx 的风格
- 新增模块放在 `packaging/runtime/admin/`
- 可选依赖用 try/except 检测可用性

### 文档

- 用户可见的行为变更要更新文档
- 新 API 要更新 `docs/api-contract.md`
- 文档站页面在 `docs/` 下

## 提交规范

```
type: 简短描述

type 取值：
  feat:     新功能
  fix:      修 bug
  docs:     文档
  refactor: 重构
  test:     测试
  packaging: 构建/打包
```

示例：

```
feat: 模型下载支持 ModelScope 与镜像端点

- 新增 admin 模块（HuggingFace + ModelScope 下载）
- Models 面板加下载入口
- laya-ctl 加 download 命令
```

## 测试要求

- 新功能要有对应测试
- 改动现有行为要跑相关测试
- 发版前跑完整集成测试

```bash
# 单元
cd apps/laya-mac && swift run ServiceCoreChecks

# 集成
./test_integration.sh

# 性能（发版前）
./packaging/scripts/perf.sh --model-root "$PWD/build/models"
```

## Pull Request

1. 确保所有测试通过
2. 更新相关文档
3. 写清楚改动内容（what + why）
4. 关联 issue（如适用）

## 报告 Bug

请包含：

- macOS 版本与硬件
- 复现步骤
- 期望行为与实际行为
- 日志（`laya-ctl logs -n 100`）

## 提出功能建议

请说明：

- 想解决什么问题
- 期望的使用方式
- 有没有参考实现

## 许可证

 contributions 将采用与项目相同的 MIT 许可证。