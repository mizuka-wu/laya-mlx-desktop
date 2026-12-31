# VitePress 文档站点

基于 VitePress 构建的 Laya MLX Desktop 文档网站。

## 🚀 快速开始

### 本地开发

```bash
# 安装依赖
npm install

# 启动开发服务器
npm run docs:dev

# 访问 http://localhost:5173
```

### 构建

```bash
# 构建静态站点
npm run docs:build

# 预览构建结果
npm run docs:preview
```

### 部署

```bash
# 部署到 GitHub Pages
./deploy-docs.sh
```

## 📁 项目结构

```
docs/
├── .vitepress/
│   ├── config.ts          # VitePress 配置
│   └── dist/              # 构建产物（不提交）
├── index.md               # 首页
├── guide/                 # 用户指南
│   ├── index.md
│   ├── quick-start.md
│   ├── model-download.md
│   ├── model-management.md
│   └── service-management.md
├── api/                   # API 参考（待创建）
└── dev/                   # 开发文档（待创建）
```

## 📝 文档内容

### 用户指南（/guide/）

- **简介** - 项目介绍和特性
- **快速开始** - 安装和基本使用
- **模型下载** - 从 HuggingFace/ModelScope 下载模型
- **模型管理** - 管理已下载的模型
- **服务管理** - 管理服务进程

### API 参考（/api/）

- **推理 API** - `/v1/systemone`, `/v1/route`
- **Admin API** - 模型下载和管理
- **MCP API** - Model Context Protocol

### 开发文档（/dev/）

- **架构设计** - 系统架构和技术选型
- **构建指南** - 如何构建和打包
- **测试指南** - 测试策略和实践
- **贡献指南** - 如何贡献代码

## 🎨 主题定制

### 颜色

在 `docs/.vitepress/config.ts` 中配置主题颜色：

```typescript
themeConfig: {
  // ...
}
```

### 侧边栏

侧边栏配置在 `config.ts` 的 `sidebar` 字段中。

### 搜索

内置本地搜索，支持中文：

```typescript
search: {
  provider: 'local',
  options: {
    translations: {
      button: {
        buttonText: '搜索'
      }
    }
  }
}
```

## 🚢 部署

### GitHub Pages（推荐）

项目已配置 GitHub Actions 自动部署：

1. 推送到 `main` 分支
2. GitHub Actions 自动构建和部署
3. 访问 `https://mizuka-wu.github.io/laya-mlx-desktop/`

### 手动部署

```bash
# 构建
npm run docs:build

# 部署到 GitHub Pages
npx gh-pages -d docs/.vitepress/dist
```

### 其他平台

- **Netlify**: 连接仓库，设置 build command 为 `npm run docs:build`
- **Vercel**: 导入仓库，选择 VitePress 预设
- **Cloudflare Pages**: 连接仓库，配置构建命令

## 🔧 配置说明

### VitePress 配置

主配置文件：`docs/.vitepress/config.ts`

主要配置项：
- `title` - 网站标题
- `description` - 网站描述
- `themeConfig` - 主题配置
- `markdown` - Markdown 扩展
- `vite` - Vite 配置

### 添加新页面

1. 在 `docs/` 下创建 `.md` 文件
2. 在 `config.ts` 的 `sidebar` 中添加链接
3. 重新构建

### 自定义组件

在 `docs/.vitepress/theme/` 中创建 Vue 组件：

```vue
<!-- docs/.vitepress/theme/Custom.vue -->
<template>
  <div class="custom">自定义内容</div>
</template>
```

在 `config.ts` 中注册。

## 📚 文档编写

### Markdown 增强

VitePress 支持：

- 代码行号：`​```ts:1,3-5`
- 容器：`::: tip`, `::: warning`, `::: details`
- 徽章：使用 shields.io

### 示例

````markdown
# 标题

::: tip 提示
这是一个提示框
:::

​```ts:1,3
const x = 1
const y = 2  // 这行会有行号
const z = 3
​```
````

## 🐛 故障排查

### 构建失败

检查：
1. Node.js 版本 >= 18
2. 依赖是否安装：`npm install`
3. Markdown 语法是否正确

### 样式问题

检查：
1. 浏览器缓存
2. 自定义 CSS 是否正确
3. 主题配置

### 搜索不工作

检查：
1. 搜索配置是否正确
2. 文档是否已构建
3. 浏览器控制台错误

## 📖 相关文档

- [VitePress 官方文档](https://vitepress.dev/)
- [Vue 3 文档](https://vuejs.org/)
- [Markdown 指南](https://www.markdownguide.org/)

## 📄 许可证

MIT License