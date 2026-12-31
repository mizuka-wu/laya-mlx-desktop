# MCP API

Laya 通过 Model Context Protocol（MCP）暴露推理能力，走 stdio 传输。

## 启动

```bash
python -m laya_mlx.mcp.server
```

stdio 模式，没有端口，因此没有"端口冲突"问题。

## 工具

MCP server 注册 10 个工具：

| MCP 工具 | 对应 HTTP |
|---|---|
| `laya_status` | `/health` |
| `laya_route` | `/v1/route` |
| `laya_route_batch` | `/v1/route`（批量） |
| `laya_predict` | `/v1/systemone` |
| `laya_predict_batch` | `/v1/systemone/batch` |
| `laya_predict_long` | 只有 MCP 侧有 |
| `laya_shortlist` | 只有 MCP 侧有 |
| `laya_tournament` | 只有 MCP 侧有 |
| `laya_decide` | 只有 MCP 侧有 |
| `laya_preset` | 只有 MCP 侧有 |

## laya_predict_long

不是 `/v1/systemone` 的别名：它把放不进一个窗口的 state 按重叠窗口扫一遍
再按题聚合（noul 取最强窗口，choice/score 取最自信窗口）。

`laya_predict` 只读第一个窗口，所以"长文本"这件事在两个表面上的答案不一样。

## 与 HTTP 的对应关系

`laya_status` 与 `/health` 共用同样的键（`device`、`device_is_preference`），
这是刻意的：源码注释写着 "Same convention, and the same three keys, as
`laya_status` over MCP"。

## 配置

MCP server 读取与 HTTP server 相同的环境变量：

- `LAYA_MODELS` - 预加载的 checkpoint
- `LAYA_DEVICE` - 推理设备
- `LAYA_API_KEY` - 不影响 MCP（stdio 无网络）

## 握手示例

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"client","version":"1.0"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
```

响应中的 `serverInfo` 会报出版本（如 `laya 0.13.0`）。