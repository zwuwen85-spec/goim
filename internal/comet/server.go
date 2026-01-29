package comet

import (
	"context"
	"fmt"
	"math/rand"
	"os"
	"time"

	"github.com/Terry-Mao/goim/api/logic"
	"github.com/Terry-Mao/goim/internal/comet/conf"
	log "github.com/golang/glog"
	"github.com/zhenjl/cityhash"
	"google.golang.org/grpc"
	"google.golang.org/grpc/balancer/roundrobin"
	"google.golang.org/grpc/keepalive"
)

const (
	minServerHeartbeat = time.Minute * 10
	maxServerHeartbeat = time.Minute * 30
	// grpc options
	grpcInitialWindowSize     = 1 << 24
	grpcInitialConnWindowSize = 1 << 24
	grpcMaxSendMsgSize        = 1 << 24
	grpcMaxCallMsgSize        = 1 << 24
	grpcKeepAliveTime         = time.Second * 10
	grpcKeepAliveTimeout      = time.Second * 3
	grpcBackoffMaxDelay       = time.Second * 3
)

func newLogicClient(c *conf.RPCClient) logic.LogicClient {
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(c.Dial))
	defer cancel()
	conn, err := grpc.DialContext(ctx, "discovery://default/goim.logic",
		[]grpc.DialOption{
			grpc.WithInsecure(),
			grpc.WithInitialWindowSize(grpcInitialWindowSize),
			grpc.WithInitialConnWindowSize(grpcInitialConnWindowSize),
			grpc.WithDefaultCallOptions(grpc.MaxCallRecvMsgSize(grpcMaxCallMsgSize)),
			grpc.WithDefaultCallOptions(grpc.MaxCallSendMsgSize(grpcMaxSendMsgSize)),
			grpc.WithBackoffMaxDelay(grpcBackoffMaxDelay),
			grpc.WithKeepaliveParams(keepalive.ClientParameters{
				Time:                grpcKeepAliveTime,
				Timeout:             grpcKeepAliveTimeout,
				PermitWithoutStream: true,
			}),
			grpc.WithBalancerName(roundrobin.Name),
		}...)
	if err != nil {
		panic(err)
	}
	return logic.NewLogicClient(conn)
}

// Server is comet server.
type Server struct {
	c         *conf.Config
	round     *Round    // accept round store
	buckets   []*Bucket // subkey bucket
	bucketIdx uint32

	serverID  string
	rpcClient logic.LogicClient
}

// NewServer returns a new Server.
func NewServer(c *conf.Config) *Server {
	s := &Server{
		c:         c,
		round:     NewRound(c),
		rpcClient: newLogicClient(c.RPCClient),
	}
	// init bucket
	s.buckets = make([]*Bucket, c.Bucket.Size)
	s.bucketIdx = uint32(c.Bucket.Size)
	for i := 0; i < c.Bucket.Size; i++ {
		s.buckets[i] = NewBucket(c.Bucket)
	}
	s.serverID = c.Env.Host
	go s.onlineproc()
	go s.healthCheck()
	return s
}

// Buckets return all buckets.
func (s *Server) Buckets() []*Bucket {
	return s.buckets
}

// Bucket get the bucket by subkey.
func (s *Server) Bucket(subKey string) *Bucket {
	idx := cityhash.CityHash32([]byte(subKey), uint32(len(subKey))) % s.bucketIdx
	if conf.Conf.Debug {
		log.Infof("%s hit channel bucket index: %d use cityhash", subKey, idx)
	}
	return s.buckets[idx]
}

// RandServerHearbeat rand server heartbeat.
func (s *Server) RandServerHearbeat() time.Duration {
	return (minServerHeartbeat + time.Duration(rand.Int63n(int64(maxServerHeartbeat-minServerHeartbeat))))
}

// Close close the server.
func (s *Server) Close() (err error) {
	return
}

func (s *Server) onlineproc() {
	for {
		var (
			allRoomsCount map[string]int32
			err           error
		)
		roomCount := make(map[string]int32)
		for _, bucket := range s.buckets {
			for roomID, count := range bucket.RoomsCount() {
				roomCount[roomID] += count
			}
		}
		if allRoomsCount, err = s.RenewOnline(context.Background(), s.serverID, roomCount); err != nil {
			time.Sleep(time.Second)
			continue
		}
		for _, bucket := range s.buckets {
			bucket.UpRoomsCount(allRoomsCount)
		}
		time.Sleep(time.Second * 10)
	}
}

// healthCheck periodically checks and cleans up stale connections
func (s *Server) healthCheck() {
	// Debug: always log to see if this is called
	fmt.Fprintf(os.Stderr, "=== healthCheck() called, enabled: %v ===\n", s.c.HealthCheck != nil && s.c.HealthCheck.Enabled)

	if s.c.HealthCheck == nil || !s.c.HealthCheck.Enabled {
		fmt.Fprintf(os.Stderr, "=== healthCheck disabled, returning ===\n")
		return
	}

	interval := time.Duration(s.c.HealthCheck.Interval)
	if interval <= 0 {
		interval = time.Minute * 2 // default 2 minutes
	}

	ticker := time.NewTicker(interval)
	defer ticker.Stop()

	log.Infof("[HealthCheck] Started with interval: %v, stale threshold: %d", interval, s.c.HealthCheck.StaleThreshold)
	fmt.Fprintf(os.Stderr, "=== [HealthCheck] Started with interval: %v, stale threshold: %d ===\n", interval, s.c.HealthCheck.StaleThreshold)

	for range ticker.C {
		s.cleanupStaleConnections()
	}
}

// cleanupStaleConnections removes channels that have been inactive for too long
func (s *Server) cleanupStaleConnections() {
	var totalCleaned int
	var totalChannels int

	staleThreshold := s.c.HealthCheck.StaleThreshold
	if staleThreshold <= 0 {
		staleThreshold = 45 // default: 90% of 50
	}

	maxChannels := s.c.HealthCheck.MaxChannels
	if maxChannels <= 0 {
		maxChannels = 5000
	}

	for _, bucket := range s.buckets {
		cleaned := bucket.CleanupStaleChannels(staleThreshold)
		totalCleaned += cleaned
		totalChannels += bucket.ChannelCount()
	}

	if totalCleaned > 0 {
		log.Infof("[HealthCheck] Cleaned %d stale connections, active channels: %d", totalCleaned, totalChannels)
	}

	// Log warning if connection count is abnormally high
	if totalChannels > maxChannels {
		log.Warningf("[HealthCheck] Unusually high channel count: %d (max: %d), may indicate connection leak", totalChannels, maxChannels)
	}
}
