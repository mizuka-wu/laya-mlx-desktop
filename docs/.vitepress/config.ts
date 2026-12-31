import { defineConfig } from 'vitepress'

export default defineConfig({
  title: 'Laya MLX Desktop',
  description: 'Laya-MLX 本地服务化与 macOS Tray 客户端',
  // GitHub Pages 把站点挂在仓库名子路径下：
  // https://mizuka-wu.github.io/laya-mlx-desktop/
  // 
  // 部署时用 VITEPRESS_BASE=/laya-mlx-desktop/ npm run docs:build
  // 本地开发不设变量，默认 base='/'，直接访问 localhost:5173/
  base: process.env.VITEPRESS_BASE || '/',
  
  themeConfig: {
    logo: '/logo.svg',
    
    nav: [
      { text: '首页', link: '/' },
      { text: '文档', link: '/guide/' },
      { text: 'API', link: '/api/' },
      { text: 'GitHub', link: 'https://github.com/mizuka-wu/laya-mlx-desktop' }
    ],

    sidebar: {
      '/guide/': [
        {
          text: '入门',
          items: [
            { text: '简介', link: '/guide/' },
            { text: '快速开始', link: '/guide/quick-start' },
            { text: '安装', link: '/guide/installation' }
          ]
        },
        {
          text: '核心功能',
          items: [
            { text: '模型下载', link: '/guide/model-download' },
            { text: '模型管理', link: '/guide/model-management' },
            { text: '服务管理', link: '/guide/service-management' }
          ]
        },
        {
          text: '配置',
          items: [
            { text: '基本配置', link: '/guide/configuration' },
            { text: '镜像配置', link: '/guide/mirror-config' },
            { text: '高级配置', link: '/guide/advanced-config' }
          ]
        }
      ],
      
      '/api/': [
        {
          text: 'API 参考',
          items: [
            { text: '概述', link: '/api/' },
            { text: '推理 API', link: '/api/inference' },
            { text: 'Admin API', link: '/api/admin' },
            { text: 'MCP API', link: '/api/mcp' }
          ]
        }
      ],
      
      '/dev/': [
        {
          text: '开发文档',
          items: [
            { text: '架构设计', link: '/dev/architecture' },
            { text: '构建指南', link: '/dev/build' },
            { text: '测试指南', link: '/dev/testing' },
            { text: '贡献指南', link: '/dev/contributing' }
          ]
        }
      ]
    },

    socialLinks: [
      { icon: 'github', link: 'https://github.com/mizuka-wu/laya-mlx-desktop' }
    ],

    footer: {
      message: 'Released under the MIT License.',
      copyright: 'Copyright © 2026 Laya MLX Desktop'
    },

    search: {
      provider: 'local',
      options: {
        translations: {
          button: {
            buttonText: '搜索',
            buttonAriaLabel: '搜索'
          },
          modal: {
            noResultsText: '无法找到相关结果',
            resetButtonTitle: '清除查询条件',
            footer: {
              selectText: '选择',
              navigateText: '切换',
              closeText: '关闭'
            }
          }
        }
      }
    },

    outline: {
      level: [2, 3],
      label: '本页目录'
    },

    docFooter: {
      prev: '上一页',
      next: '下一页'
    },

    lastUpdated: {
      text: '最后更新于',
      formatOptions: {
        dateStyle: 'short',
        timeStyle: 'medium'
      }
    },

    returnToTopLabel: '返回顶部',
    sidebarMenuLabel: '菜单',
    darkModeSwitchLabel: '外观',
    lightModeSwitchTitle: '切换到浅色模式',
    darkModeSwitchTitle: '切换到深色模式'
  },

  markdown: {
    lineNumbers: true
  },

  vite: {
    server: {
      port: 5173
    }
  }
})