# Laya MLX Desktop 文档站点

基于 VitePress 构建的文档网站。

## 本地开发

### 安装依赖

```bash
npm install
```

### 启动开发服务器

```bash
npm run docs:dev
```

访问 `localhost:5173`

### 构建静态站点

```bash
npm run docs:build
```

构建产物在 `docs/.vitepress/dist/`

### 预览构建结果

```bash
npm run docs:preview
```

## 部署

### GitHub Pages

1. 构建静态站点：
```bash
npm run docs:build
```

2. 部署到 GitHub Pages：
```bash
# 安装 gh-pages
npm install -D gh-pages

# 部署
npx gh-pages -d docs/.vitepress/dist
```

3. 在 GitHub 仓库设置中启用 GitHub Pages，选择 `gh-pages` 分支

### Netlify

1. 连接 GitHub 仓库
2. 配置构建设置：
   - Build command: `npm run docs:build`
   - Publish directory: `docs/.vitepress/dist`

### Vercel

1. 连接 GitHub 仓库
2. 配置：
   - Framework Preset: VitePress
   - Build Command: `npm run docs:build`
   - Output Directory: `docs/.vitepress/dist`

## 文档结构

```
docs/
├── .vitepress/
│   ├── config.ts          # VitePress 配置
│   └── theme/             # 自定义主题（可选）
├── index.md               # 首页
├── guide/                 # 用户指南
│   ├── index.md
│   ├── quick-start.md
│   ├── model-download.md
│   ├── model-management.md
│   └── service-management.md
├── api/                   # API 参考
│   ├── index.md
│   ├── inference.md
│   ├── admin.md
│   └── mcp.md
└── dev/                   # 开发文档
    ├── index.md
    ├── architecture.md
    ├── build.md
    ├── testing.md
    └── contributing.md
```

## 编写文档

### Markdown 增强

VitePress 支持标准的 Markdown 语法，还提供了一些增强功能：

- 代码行号：使用 `​```ts:1,2-3` 语法
- 容器：自定义提示框
- 徽章： shields.io 徽章

### 示例

````markdown
# 标题

正文内容

## 二级标题

```ts:1,3-5
const x = 1
const y = 2
const z = 3
```

::: tip 提示
这是一个提示框
:::

::: warning 注意
这是一个警告框
:::

::: details 点击展开
这是可折叠内容
:::
````

### 侧边栏配置

在 `docs/.vitepress/config.ts` 中配置侧边栏：

```typescript
sidebar: {
  '/guide/': [
    {
      text: '入门',
      items: [
        { text: '简介', link: '/guide/' },
        { text: '快速开始', link: '/guide/quick-start' }
      ]
    }
  ]
}
```

## 主题定制

### 自定义颜色

在 `docs/.vitepress/theme/custom.css` 中：

```css
:root {
  --vp-c-brand: #646cff;
  --vp-c-brand-light: #747bff;
  --vp-c-brand-dark: #5a67d8;
}
```

### 自定义组件

在 `docs/.vitepress/theme/` 中创建 Vue 组件：

```vue
<!-- docs/.vitepress/theme/CustomComponent.vue -->
<template>
  <div class="custom">自定义组件</div>
</template>
```

在 `docs/.vitepress/theme/index.ts` 中注册：

```typescript
import CustomComponent from './CustomComponent.vue'

export default {
  enhance: ({ app }) => {
    app.component('CustomComponent', CustomComponent)
  }
}
```

## 搜索

VitePress 内置本地搜索，配置在 `config.ts` 中：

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

## 性能优化

### 图片优化

使用 VitePress 内置的图片优化：

```markdown
![描述](/images/example.png)
```

### 代码分割

VitePress 自动进行代码分割，无需额外配置。

### 预加载

在 `config.ts` 中配置预加载：

```typescript
vite: {
  build: {
    rollupOptions: {
      output: {
        manualChunks: {
          'vendor': ['vue']
        }
      }
    }
  }
}
```

## 故障排查

### 构建失败

检查：
1. Node.js 版本 >= 18
2. 依赖是否安装完整
3. Markdown 语法是否正确

### 样式问题

检查：
1. 自定义 CSS 是否正确加载
2. 主题配置是否正确
3. 浏览器缓存

### 搜索不工作

检查：
1. 搜索配置是否正确
2. 文档是否已构建
3. 浏览器控制台是否有错误

## 贡献

欢迎改进文档！请：

1. Fork 仓库
2. 创建分支
3. 提交修改
4. 发起 Pull Request

## 许可证

MIT