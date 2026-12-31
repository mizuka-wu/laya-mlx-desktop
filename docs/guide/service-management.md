# 服务管理

管理 Laya 服务进程。

## 启动服务

### 通过 UI

1. 点击菜单栏的 Laya 图标
2. 选择 "Start Service"
3. 等待状态变为 "Running"

### 通过命令行

```bash
# 启动服务
/Applications/Laya.app/Contents/Resources/bin/laya-serve &
```

## 停止服务

### 通过 UI

1. 点击菜单栏的 Laya 图标
2. 选择 "Stop Service"

### 通过命令行

```bash
# 找到进程
ps aux | grep laya-serve

# 停止服务
kill <pid>
```

## 重启服务

### 通过 UI

1. 先 "Stop Service"
2. 再 "Start Service"

### 自动重启

在 Settings 中可以启用"服务掉了自动重启"：

- 最多重启 3 次
- 使用递增退避策略
- 避免无限重启

## 服务状态

### 查看状态

点击菜单栏图标，状态显示在菜单顶部：

- **Running** - 服务正在运行
- **Stopped** - 服务已停止
- **Error** - 服务出错

### 健康检查

```bash
# 检查服务健康状态
curl http://127.0.0.1:8000/health

# 返回：
# {"status":"ok","loaded":["model-name"],...}
```

## 端口配置

### 修改端口

1. 打开 **Settings**
2. 找到"端口与目录"区域
3. 修改端口号（默认 8000）
4. 保存
5. 重启服务

### 通过 API

```bash
curl -X POST http://127.0.0.1:8000/admin/config \
  -H "Content-Type: application/json" \
  -d '{"port": 8080}'
```

### 端口冲突

如果端口被占用：
1. 检查哪个进程占用了端口：`lsof -i :8000`
2. 停止占用端口的进程
3. 或修改 Laya 的端口配置

## 网络配置

### 监听范围

在 Settings → 网络 中配置：

- **只允许本机（127.0.0.1）** - 默认，安全
- **允许局域网访问（0.0.0.0）** - 需要配置访问令牌

### 访问令牌

如果开放局域网访问，必须配置访问令牌：

1. 在 Settings → 网络 中设置"访问令牌"
2. 客户端请求时需要带上令牌：
   ```bash
   curl -H "Authorization: Bearer <token>" \
     http://192.168.1.100:8000/v1/systemone
   ```

## 日志

### 查看日志

点击菜单栏图标 → Logs 查看日志。

### 日志级别

在 Settings → 日志 中配置：

- **全部（info）** - 默认，显示所有日志
- **警告与错误（warning）** - 只显示警告和错误
- **只看错误（error）** - 只显示错误

### 日志位置

```
~/Library/Application Support/Laya/logs/
```

## 开机启动

### 启用

1. 打开 **Settings**
2. 勾选"登录时启动 Laya"
3. 保存

### 禁用

1. 打开 **Settings**
2. 取消勾选"登录时启动 Laya"
3. 保存

## 退出后保持运行

### 启用

1. 打开 **Settings**
2. 勾选"退出 Laya 后让服务继续运行"
3. 保存

这样退出 Tray 应用后，服务进程仍会继续运行。

### 禁用

取消勾选该选项，退出 Tray 时会同时停止服务。

## 性能监控

### 查看资源使用

```bash
# 查看进程资源使用
ps aux | grep laya-serve

# 或使用活动监视器
```

### 限制并发

通过环境变量限制并发请求数：

```bash
export LAYA_MAX_CONCURRENT=8
```

默认值为 16。

## 故障排查

### 服务无法启动

检查：
1. 端口是否被占用
2. 模型文件是否存在
3. 日志中的错误信息
4. 磁盘空间是否充足

### 服务频繁崩溃

检查：
1. 内存是否充足
2. 模型文件是否完整
3. 日志中的错误信息
4. 尝试减少并发数

### 健康检查失败

可能原因：
1. 服务正在启动中
2. 服务过载（503）
3. 服务崩溃

解决方法：
1. 等待几秒后重试
2. 检查日志
3. 重启服务

## 下一步

- [配置](/guide/configuration) - 详细配置说明
- [API 参考](/api/) - API 文档