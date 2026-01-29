#!/bin/bash
# 自动清理僵尸连接的脚本

echo "=== Starting Connection Cleanup ==="
echo "Time: $(date)"

# 1. 停止所有 Comet 进程
echo ""
echo "1. Stopping Comet processes..."
pkill -9 -f "target/comet" 2>/dev/null
pkill -9 -f "bin/comet" 2>/dev/null
sleep 2
echo "   ✓ Comet processes stopped"

# 2. 清理 Redis 中的连接数据
echo ""
echo "2. Cleaning Redis..."
docker exec goim-redis-1 redis-cli FLUSHDB > /dev/null 2>&1
echo "   ✓ Redis cleared"

# 3. 等待端口释放
echo ""
echo "3. Waiting for ports to be released..."
sleep 3

# 4. 重新启动 Comet
echo ""
echo "4. Restarting Comet..."
cd /Users/playplus/goim/goim

# 检查配置文件
if [ -f "target/comet.toml" ]; then
    CONFIG="target/comet.toml"
else
    CONFIG="cmd/comet/comet-example.toml"
fi

nohup ./target/comet -conf=$CONFIG \
    -node.region=sh \
    -node.zone=sh001 \
    -node.deploy.env=dev \
    -node.host=comet1 \
    -node.addrs=127.0.0.1 \
    -node.weight=10 > logs/comet.log 2>&1 &

COMET_PID=$!
echo "   ✓ Comet restarted (PID: $COMET_PID)"

# 5. 等待 Comet 启动
echo ""
echo "5. Waiting for Comet to be ready..."
sleep 3

# 6. 验证 Comet 是否正常运行
if lsof -i :3102 > /dev/null 2>&1; then
    echo "   ✓ Comet is listening on port 3102"
else
    echo "   ❌ Comet failed to start!"
    exit 1
fi

# 7. 检查 Discovery 注册
echo ""
echo "6. Checking Discovery registration..."
sleep 2
DISCOVERY_CHECK=$(curl -s 'http://127.0.0.1:7171/discovery/fetch?appid=goim.comet&env=dev&status=1' 2>/dev/null | grep -c "goim.comet" || echo 0)
if [ $DISCOVERY_CHECK -gt 0 ]; then
    echo "   ✓ Comet registered with Discovery"
else
    echo "   ⚠️  Comet may not be registered with Discovery yet"
fi

echo ""
echo "=== Cleanup Complete ==="
echo "Active connections: $(lsof -i :3102 2>/dev/null | grep ESTABLISHED | wc -l | tr -d ' ')"
echo ""
