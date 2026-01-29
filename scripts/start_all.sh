#!/bin/bash
# 完整的系统启动脚本，包含所有预防措施

cd /Users/playplus/goim/goim

echo "=== GoIM System Startup with Prevention ==="
echo "Time: $(date)"
echo ""

# 颜色定义
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# 检查函数
check_service() {
    NAME=$1
    PORT=$2
    if lsof -i :$PORT > /dev/null 2>&1; then
        echo -e "${GREEN}✓${NC} $NAME is running (port $PORT)"
        return 0
    else
        echo -e "${RED}✗${NC} $NAME is not running (port $PORT)"
        return 1
    fi
}

# 1. 清理之前的残留进程和连接
echo "1. Cleaning up previous resources..."
pkill -9 -f "target/comet" 2>/dev/null
pkill -9 -f "bin/comet" 2>/dev/null
docker exec goim-redis-1 redis-cli FLUSHDB > /dev/null 2>&1
sleep 2
echo -e "${GREEN}✓${NC} Cleanup complete"
echo ""

# 2. 启动 Discovery（如果未运行）
echo "2. Starting Discovery..."
if ! check_service "Discovery" 7171; then
    nohup /Users/playplus/go/bin/discovery -conf=/Users/playplus/goim/discovery/cmd/discovery/discovery.toml > logs/discovery.log 2>&1 &
    sleep 2
    if check_service "Discovery" 7171; then
        echo -e "${GREEN}✓${NC} Discovery started"
    else
        echo -e "${RED}✗${NC} Discovery failed to start"
        exit 1
    fi
fi
echo ""

# 3. 检查 Kafka
echo "3. Checking Kafka..."
if docker ps | grep -q "goim-kafka-1"; then
    if nc -zv 127.0.0.1 9092 2>&1 | grep -q "succeeded"; then
        echo -e "${GREEN}✓${NC} Kafka is running"
    else
        echo -e "${YELLOW}⚠${NC} Kafka container exists but not accessible, restarting..."
        docker restart goim-kafka-1
        sleep 5
    fi
else
    echo -e "${RED}✗${NC} Kafka container not found"
fi
echo ""

# 4. 检查 Redis
echo "4. Checking Redis..."
if docker ps | grep -q "goim-redis-1"; then
    echo -e "${GREEN}✓${NC} Redis is running"
else
    echo -e "${RED}✗${NC} Redis container not found"
fi
echo ""

# 5. 启动 Comet
echo "5. Starting Comet..."
if [ -f "target/comet" ]; then
    nohup ./target/comet -conf=target/comet.toml \
        -node.region=sh \
        -node.zone=sh001 \
        -node.deploy.env=dev \
        -node.host=comet1 \
        -node.addrs=127.0.0.1 \
        -node.weight=10 > logs/comet.log 2>&1 &
    sleep 3
    if check_service "Comet (WS)" 3102 && check_service "Comet (RPC)" 3109; then
        echo -e "${GREEN}✓${NC} Comet started"
    else
        echo -e "${RED}✗${NC} Comet failed to start"
        tail -20 logs/comet.log
        exit 1
    fi
else
    echo -e "${RED}✗${NC} Comet binary not found at target/comet"
    exit 1
fi
echo ""

# 6. 启动 Logic
echo "6. Starting Logic..."
if [ -f "target/logic" ]; then
    nohup ./target/logic -conf=target/logic.toml \
        -node.region=sh \
        -node.zone=sh001 \
        -node.deploy.env=dev \
        -node.host=logic1 \
        -node.weight=10 > logs/logic.log 2>&1 &
    sleep 2
    if check_service "Logic (HTTP)" 3111 && check_service "Logic (RPC)" 3119; then
        echo -e "${GREEN}✓${NC} Logic started"
    else
        echo -e "${YELLOW}⚠${NC} Logic may not be fully started yet"
    fi
else
    echo -e "${YELLOW}⚠${NC} Logic binary not found, skipping"
fi
echo ""

# 7. 启动 Job
echo "7. Starting Job..."
if [ -f "target/job" ]; then
    nohup ./target/job -conf=target/job.toml \
        -node.region=sh \
        -node.zone=sh001 \
        -node.deploy.env=dev \
        -node.host=job1 > logs/job.log 2>&1 &
    sleep 2
    # Job doesn't have a HTTP port, just check process
    if pgrep -f "target/job" > /dev/null; then
        echo -e "${GREEN}✓${NC} Job started"
    else
        echo -e "${YELLOW}⚠${NC} Job may not be running"
    fi
else
    echo -e "${YELLOW}⚠${NC} Job binary not found, skipping"
fi
echo ""

# 8. 最终状态检查
echo "8. Final Status Check"
echo "   Service Status:"
check_service "Discovery" 7171
check_service "Comet WebSocket" 3102
check_service "Comet RPC" 3109
check_service "Logic HTTP" 3111
check_service "Logic RPC" 3119

# 检查 Docker 容器
echo "   Docker Containers:"
docker ps --format "   - {{.Names}}: {{.Status}}" | grep -E "kafka|redis"

echo ""
echo -e "${GREEN}=== System Startup Complete ===${NC}"
echo ""
echo "📝 Prevention measures enabled:"
echo "   • Comet queue sizes increased (svrProto: 50, cliProto: 50)"
echo "   • Bucket sizes increased (channel: 2048, room: 2048)"
echo "   • Main.vue onUnmounted calls disconnect()"
echo ""
echo "🔍 Monitor connections with:"
echo "   ./scripts/check_connections.sh"
echo ""
echo "🧹 Clean up if needed:"
echo "   ./scripts/cleanup_connections.sh"
echo ""
