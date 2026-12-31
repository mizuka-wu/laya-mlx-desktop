# API 参考

Laya 服务暴露两类 API：

- **推理 API** - `/v1/*`，给客户端和自动化脚本调用
- **Admin API** - `/admin/*`，给桌面端管理模型下载与配置

## 快速链接

- [推理 API](/api/inference) - `/health`、`/v1/route`、`/v1/systemone`
- [Admin API](/api/admin) - 模型下载、配置管理
- [MCP API](/api/mcp) - Model Context Protocol

## 基本约定

- 默认监听 `127.0.0.1:8000`
- 推理 API 需要 `Authorization: Bearer <key>`（配置了 `LAYA_API_KEY` 时）
- Admin API 默认不需要凭据（仅 localhost 可用）
- 所有响应都是 JSON

## 版本策略

上游没有版本协商机制。桌面端与 Python 服务是同一份构建产物，
换服务版本 = 换整个 `.app`。详见 [API 契约文档](https://github.com/mizuka-wu/laya-mlx-desktop/blob/main/docs/api-contract.md)。