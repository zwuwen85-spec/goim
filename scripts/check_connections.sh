#!/bin/bash
# 连接健康检查和清理脚本
# 定期检查并清理僵尸 WebSocket 连接

REDIS_HOST="127.0.0.1"
REDIS_PORT=6379
COMET_PORT=3102

echo "=== WebSocket Connection Health Check ==="
echo "Time: $(date)"

# 1. 检查 Redis 中的连接数
echo ""
echo "1. Checking Redis connections..."
REDIS_KEYS=$(docker exec goim-redis-1 redis-cli keys "user_*" 2>/dev/null | wc -l)
echo "   Registered users in Redis: $REDIS_KEYS"

# 2. 检查实际活跃的 WebSocket 连接
echo ""
echo "2. Checking active WebSocket connections..."
ACTIVE_CONNS=$(lsof -i :$COMET_PORT 2>/dev/null | grep ESTABLISHED | wc -l | tr -d ' ')
echo "   Active WebSocket connections: $ACTIVE_CONNS"

# 3. 计算差异（僵尸连接）
ZOMBIE_CONNS=$((REDIS_KEYS - ACTIVE_CONNS))
echo ""
echo "3. Zombie connections detected: $ZOMBIE_CONNS"

# 4. 如果僵尸连接过多，发出警告并建议清理
if [ $ZOMBIE_CONNS -gt 50 ]; then
    echo ""
    echo "⚠️  WARNING: Too many zombie connections detected!"
    echo "   This may cause message queue overflow and connection issues."
    echo ""
    echo "Recommended actions:"
    echo "  1. Clear Redis: docker exec goim-redis-1 redis-cli FLUSHDB"
    echo "  2. Restart Comet: pkill -f target/comet && ./start_comet.sh"
    echo ""
elif [ $ZOMBIE_CONNS -gt 20 ]; then
    echo ""
    echo "⚠️  NOTICE: Some zombie connections detected."
    echo "   Monitor the situation and consider cleanup if it worsens."
    echo ""
else
    echo ""
    echo "✅ Connection health is normal."
    echo ""
fi

# 5. 检查 Comet 进程状态
echo "4. Checking Comet process status..."
COMET_PROC=$(ps aux | grep -E "target/comet|bin/comet" | grep -v grep | wc -l | tr -d ' ')
echo "   Comet processes running: $COMET_PROC"

if [ $COMET_PROC -eq 0 ]; then
    echo "   ❌ Comet is not running!"
elif [ $COMET_PROC -gt 2 ]; then
    echo "   ⚠️  Multiple Comet processes detected (possible duplicates)"
else
    echo "   ✅ Comet process count is normal"
fi

echo ""
echo "=== Check Complete ==="
echo ""

# 返回僵尸连接数作为退出码
if [ $ZOMBIE_CONNS -gt 50 ]; then
    exit 1
elif [ $ZOMBIE_CONNS -gt 20 ]; then
    exit 2
else
    exit 0
fi
