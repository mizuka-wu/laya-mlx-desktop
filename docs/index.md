# Laya MLX Desktop

<LayaMLXDesktop />

## 简介

Laya-MLX Desktop 是一个面向 Apple Silicon Mac 用户的本地推理服务产品。用户下载安装一个 macOS 应用即可启动和管理 Laya 服务，不需要自行安装、配置 Python、MLX 或项目依赖。

## 特性

- 🚀 **一键安装** - 内嵌 Python Runtime，无需配置环境
- 🤖 **本地推理** - 基于 MLX，Apple Silicon 原生加速
- 📥 **模型下载** - 支持 HuggingFace 和 ModelScope
- 🎛️ **菜单栏控制** - SwiftUI Tray 客户端， easy to use
- 🔒 **本地优先** - 默认仅监听 localhost，保护隐私

## 快速开始

```bash
# 下载 DMG
# 安装到 /Applications
# 启动应用
```

详细的安装和使用说明请查看 [快速开始指南](/guide/quick-start)。

## 核心功能

### 模型下载

支持从 HuggingFace 和 ModelScope（魔搭）下载模型：

- 实时进度显示
- 速度统计
- 剩余时间估算
- 镜像加速配置

[了解更多 →](/guide/model-download)

### 服务管理

- 自动启动/停止
- 健康检查
- 日志查看
- 端口配置

[了解更多 →](/guide/service-management)

## 文档

- [用户指南](/guide/) - 面向最终用户的使用说明
- [API 参考](/api/) - HTTP 和 MCP API 文档
- [开发文档](/dev/) - 架构设计和开发指南

## 平台支持

| 项目 | 支持情况 |
|---|---|
| macOS | 27+ (最新主版本) |
| CPU | Apple Silicon (M1/M2/M3/M4) |
| 推理后端 | MLX |
| Python | 内嵌 CPython 3.13 |

## 贡献

欢迎贡献代码！请查看 [贡献指南](/dev/contributing)。

## 许可证

本项目采用 MIT 许可证。