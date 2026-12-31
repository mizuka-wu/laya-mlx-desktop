---
title: 简介
---

# Laya MLX Desktop

Laya-MLX Desktop 是一个面向 Apple Silicon Mac 用户的本地推理服务产品。

## 目标

把 Laya-MLX 从"开发者命令行工具"改造成面向普通用户的 macOS 应用：

- 用户下载安装一个 macOS 应用即可启动和管理 Laya 服务
- 不需要自行安装、配置 Python、MLX 或项目依赖
- 提供友好的图形界面管理模型和服务

## 技术路线

- 保留现有 Python/MLX 推理实现，**不重写推理引擎**
- 将 CPython、Laya-MLX 及其运行依赖打包进 `.app`
- Swift + SwiftUI 实现菜单栏客户端（Tray）
- Swift 进程管理器负责启动、停止、健康检查、日志与异常恢复
- HTTP/MCP 服务复用仓库已有实现
- 模型权重与安装包分离，首次使用时下载并缓存

## 核心特性

### 🚀 一键安装

内嵌完整的 Python Runtime，用户无需配置环境：

- CPython 3.13.18
- MLX 0.32.5
- 所有依赖已锁定和验证

### 🤖 本地推理

基于 Apple MLX 框架，充分利用 Apple Silicon 的 GPU 加速：

- Metal 后端原生支持
- 本地模型加载
- 离线推理能力

### 📥 模型下载

支持从多个平台下载模型：

- **HuggingFace** - 全球最大的模型平台
- **ModelScope（魔搭）** - 国内访问更快
- 可配置镜像加速
- 实时进度追踪

### 🎛️ 菜单栏控制

SwiftUI 实现的菜单栏客户端：

- 服务状态监控
- 模型管理
- 日志查看
- 配置管理

### 🔒 本地优先

默认仅监听 localhost，保护用户隐私：

- 默认绑定 127.0.0.1
- 局域网访问需显式配置
- 支持访问令牌

## 架构

```
Laya.app
├── Tray Client (SwiftUI)
├── Process Manager (Swift)
└── Python Runtime
    ├── CPython 3.13
    ├── MLX 0.32.5
    └── Laya-MLX 0.13.0

独立后台服务进程
└── laya-mlx-serve
    ├── HTTP API
    ├── MCP Server
    └── Admin API
```

## 下一步

- [快速开始](/guide/quick-start) - 安装和使用
- [模型下载](/guide/model-download) - 下载模型
- [API 参考](/api/) - 开发集成