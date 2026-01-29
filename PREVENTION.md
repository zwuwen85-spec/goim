# GoIM WebSocket 连接问题预防方案

## 问题概述

之前遇到的三个主要问题：
1. **WebSocket 连接泄漏**：Vue HMR 导致每次热重载创建新连接但不断开旧连接
2. **Redis 中堆积僵尸连接**：服务器向僵尸连接推送消息，浪费资源
3. **消息队列溢出**：配置的队列大小太小（5），容易被填满导致阻塞

## 预防措施

### 1. 前端层面

#### 1.1 使用 WebSocket 单例模式
文件：`web/src/utils/websocketSingleton.ts`

**特性：**
- 全局只有一个 WebSocket 实例
- 自动处理重连（带最大重连次数限制）
- 页面隐藏时自动停止重连，节省资源
- 组件卸载时自动清理

**使用方法：**
```typescript
// 在 Main.vue 中
import { useWebSocket } from '@/utils/websocketSingleton'

const { connect, disconnect, messages } = useWebSocket('ws://localhost:3102/sub')
```

#### 1.2 确保组件卸载时断开连接
文件：`web/src/views/Main.vue`

```typescript
onUnmounted(() => {
  stopPolling()
  disconnect()  // ← 必须调用！
})
```

### 2. 后端配置层面

#### 2.1 增加消息队列大小
文件：`cmd/comet/comet-example.toml`

```toml
[protocol]
    timer = 32
    timerSize = 2048
    svrProto = 50      # 从 10 增加到 50
    cliProto = 50      # 从 5 增加到 50
    handshakeTimeout = "8s"

[bucket]
    size = 32
    channel = 2048     # 从 1024 增加到 2048
    room = 2048        # 从 1024 增加到 2048
    routineAmount = 64 # 从 32 增加到 64
    routineSize = 2048 # 从 1024 增加到 2048
```

### 3. 运维层面

#### 3.1 连接健康检查脚本
文件：`scripts/check_connections.sh`

**功能：**
- 检查 Redis 中的连接数
- 检查实际活跃的 WebSocket 连接
- 计算僵尸连接数量
- 发出警告并提供清理建议

**使用：**
```bash
./scripts/check_connections.sh
```

#### 3.2 自动清理脚本
文件：`scripts/cleanup_connections.sh`

**功能：**
- 停止所有 Comet 进程
- 清理 Redis 数据
- 重新启动 Comet
- 验证服务状态

**使用：**
```bash
./scripts/cleanup_connections.sh
```

#### 3.3 完整启动脚本
文件：`scripts/start_all.sh`

**功能：**
- 清理之前的残留
- 按顺序启动所有服务
- 检查每个服务的状态
- 显示预防措施摘要

**使用：**
```bash
./scripts/start_all.sh
```

## 使用建议

### 开发环境

1. **首次启动或重启所有服务：**
   ```bash
   ./scripts/start_all.sh
   ```

2. **定期检查连接健康：**
   ```bash
   # 每 10 分钟检查一次
   watch -n 600 ./scripts/check_connections.sh
   ```

3. **出现连接问题时：**
   ```bash
   ./scripts/cleanup_connections.sh
   ```

### 生产环境

1. **使用 cron 定期检查：**
   ```bash
   # 添加到 crontab
   */10 * * * * /path/to/goim/scripts/check_connections.sh
   ```

2. **设置告警：**
   - 当僵尸连接超过 50 个时发送告警
   - 当 Comet 进程异常退出时发送告警

3. **监控指标：**
   - Redis 连接数 vs 实际连接数
   - Comet 进程 CPU/内存使用
   - 消息队列深度

## 验证预防效果

### 1. 测试 WebSocket 单例

打开浏览器控制台，多次刷新页面：
```javascript
// 应该只有一个 WebSocket 连接
// 可以在 Network 标签中查看 WS 连接数量
```

### 2. 测试队列容量

```bash
# 发送大量消息后检查
./scripts/check_connections.sh
# 应该显示 "✅ Connection health is normal"
```

### 3. 测试 HMR 场景

```bash
# 启动前端开发服务器
npm run dev

# 修改代码触发 HMR
# 检查连接数应该保持为 1
```

## 配置文件对比

### 修改前
```toml
[protocol]
    svrProto = 10
    cliProto = 5

[bucket]
    channel = 1024
    room = 1024
    routineAmount = 32
    routineSize = 1024
```

### 修改后
```toml
[protocol]
    svrProto = 50     # 5x increase
    cliProto = 50     # 10x increase

[bucket]
    channel = 2048    # 2x increase
    room = 2048       # 2x increase
    routineAmount = 64 # 2x increase
    routineSize = 2048 # 2x increase
```

## 故障排查

### 问题：消息推送延迟或失败

1. **检查连接数：**
   ```bash
   ./scripts/check_connections.sh
   ```

2. **查看 Comet 日志：**
   ```bash
   tail -f logs/comet.log | grep "FAILED signal full"
   ```

3. **解决方案：**
   ```bash
   ./scripts/cleanup_connections.sh
   ```

### 问题：连接数持续增长

1. **检查前端代码：**
   - 确保使用了 `websocketSingleton.ts`
   - 确保 `onUnmounted` 调用了 `disconnect()`

2. **启用严格模式：**
   ```typescript
   // 在开发环境中启用
   if (import.meta.env.DEV) {
     (window as any).__WS_DEBUG__ = true
   }
   ```

3. **监控工具：**
   ```bash
   # 实时监控连接数
   watch -n 1 'lsof -i :3102 | grep ESTABLISHED | wc -l'
   ```

## 总结

通过以上预防措施，可以有效避免：
- ✅ WebSocket 连接泄漏
- ✅ Redis 僵尸连接堆积
- ✅ 消息队列溢出

关键点：
1. **前端使用单例模式** - 全局只有一个连接
2. **增加队列容量** - 应对突发消息量
3. **定期健康检查** - 及时发现问题
4. **自动清理脚本** - 快速恢复服务
