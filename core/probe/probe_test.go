package probe

import (
	"context"
	"errors"
	"math"
	"net"
	"strconv"
	"testing"
	"time"

	"github.com/Mrzinex/UniGate/core/parser"
)

func TestComputeStabilityMath(t *testing.T) {
	samples := []Sample{
		{RTTms: 10, OK: true},
		{RTTms: 12, OK: true},
		{RTTms: 11, OK: true},
		{OK: false},
		{RTTms: 21, OK: true},
	}
	st := ComputeStability(samples)
	if st.Samples != 5 || st.Received != 4 || st.LossPct != 20 {
		t.Fatalf("counts/loss: %+v", st)
	}
	if st.AvgRTTms != 13.5 || st.MinRTTms != 10 || st.MaxRTTms != 21 {
		t.Fatalf("rtt stats: %+v", st)
	}
	// jitter = (|12-10| + |11-12| + |21-11|) / 3 = 13/3
	if math.Abs(st.JitterMs-13.0/3.0) > 1e-9 {
		t.Fatalf("jitter = %f", st.JitterMs)
	}
}

func TestComputeStabilityEdgeCases(t *testing.T) {
	empty := ComputeStability(nil)
	if empty.LossPct != 100 || !math.IsInf(empty.Score, 1) {
		t.Fatalf("empty: %+v", empty)
	}
	allLost := ComputeStability([]Sample{{OK: false}, {OK: false}})
	if allLost.LossPct != 100 || allLost.AvgRTTms != -1 {
		t.Fatalf("all lost: %+v", allLost)
	}
	single := ComputeStability([]Sample{{RTTms: 42, OK: true}})
	if single.JitterMs != 0 || single.AvgRTTms != 42 || single.LossPct != 0 {
		t.Fatalf("single: %+v", single)
	}
}

func TestRankGaming(t *testing.T) {
	results := []Stability{
		{Name: "fast-but-lossy", LossPct: 10, JitterMs: 1, AvgRTTms: 20},
		{Name: "stable-slow", LossPct: 0, JitterMs: 2, AvgRTTms: 90},
		{Name: "stable-fast", LossPct: 0, JitterMs: 2, AvgRTTms: 40},
		{Name: "jittery", LossPct: 0, JitterMs: 15, AvgRTTms: 30},
		{Name: "dead", LossPct: 100, AvgRTTms: -1},
	}
	ranked := RankGaming(results)
	want := []string{"stable-fast", "stable-slow", "jittery", "fast-but-lossy", "dead"}
	for i, name := range want {
		if ranked[i].Name != name {
			t.Fatalf("rank %d = %s, want %s (full: %+v)", i, ranked[i].Name, name, ranked)
		}
	}
	if results[0].Name != "fast-but-lossy" {
		t.Fatal("RankGaming must not modify input")
	}
}

func listenLocal(t *testing.T) (host string, port int, closeFn func()) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			conn.Close()
		}
	}()
	h, p, _ := net.SplitHostPort(ln.Addr().String())
	portNum, _ := strconv.Atoi(p)
	return h, portNum, func() { ln.Close() }
}

func TestTCPPingLocalListener(t *testing.T) {
	host, port, closeFn := listenLocal(t)
	defer closeFn()
	delay, err := TCPPing(context.Background(), net.JoinHostPort(host, strconv.Itoa(port)), 2*time.Second, nil)
	if err != nil || delay < 0 {
		t.Fatalf("delay=%f err=%v", delay, err)
	}
	// Closed port fails.
	if _, err := TCPPing(context.Background(), "127.0.0.1:1", 500*time.Millisecond, nil); err == nil {
		t.Fatal("ping to closed port should fail")
	}
}

func TestPingNodesAndGamingProbeLocal(t *testing.T) {
	host, port, closeFn := listenLocal(t)
	defer closeFn()
	nodes := []parser.Node{
		{Name: "local", Protocol: parser.ProtoSOCKS, Server: host, Port: port},
		{Name: "dead", Protocol: parser.ProtoSOCKS, Server: "127.0.0.1", Port: 1},
	}
	results := PingNodes(context.Background(), nodes, time.Second, 4, nil)
	if results[0].DelayMs < 0 || results[1].DelayMs != -1 || results[1].Error == "" {
		t.Fatalf("results: %+v", results)
	}
	ranked := RankByDelay(results)
	if ranked[0].Name != "local" {
		t.Fatalf("ranked: %+v", ranked)
	}
	st := GamingProbe(context.Background(), nodes[0], 5, time.Millisecond, time.Second, nil)
	if st.Received != 5 || st.LossPct != 0 || st.Name != "local" {
		t.Fatalf("gaming probe: %+v", st)
	}
}

func TestRealDelayUnavailable(t *testing.T) {
	node := parser.Node{Name: "x", Server: "example.com", Port: 443}
	_, err := RealDelay(context.Background(), nil, node, "")
	if err == nil {
		t.Fatal("expected error")
	}
	var perr *Error
	if !errors.As(err, &perr) || perr.Code != "real_delay_unavailable" {
		t.Fatalf("wrong error: %v", err)
	}
}

func TestClassifyError(t *testing.T) {
	cases := []struct {
		err  error
		want string
	}{
		{nil, ""},
		{context.DeadlineExceeded, ErrKindTimeout},
		{context.Canceled, ErrKindCancelled},
		{&net.DNSError{Err: "no such host", Name: "x.invalid", IsNotFound: true}, ErrKindDNS},
		{&net.DNSError{Err: "i/o timeout", Name: "x.invalid", IsTimeout: true}, ErrKindTimeout},
		{&net.OpError{Op: "dial", Err: errors.New("connect: connection refused")}, ErrKindRefused},
		{errors.New("dial tcp 203.0.113.1:443: i/o timeout"), ErrKindTimeout},
		{errors.New("socket protect failed for fd 9"), ErrKindProtectFailed},
		{errors.New("something else entirely"), ErrKindOther},
	}
	for _, c := range cases {
		if got := ClassifyError(c.err); got != c.want {
			t.Fatalf("ClassifyError(%v) = %q, want %q", c.err, got, c.want)
		}
	}
}

func TestPingNodesErrorKindRefused(t *testing.T) {
	nodes := []parser.Node{{Name: "dead", Protocol: parser.ProtoSOCKS, Server: "127.0.0.1", Port: 1}}
	results := PingNodes(context.Background(), nodes, time.Second, 2, nil)
	if results[0].DelayMs != -1 || results[0].ErrorKind != ErrKindRefused {
		t.Fatalf("results: %+v", results)
	}
}

func TestProtectControlAbortsDial(t *testing.T) {
	host, port, closeFn := listenLocal(t)
	defer closeFn()
	control := ProtectControl(func(fd int) bool { return false })
	_, err := TCPPing(context.Background(),
		net.JoinHostPort(host, strconv.Itoa(port)), 2*time.Second, control)
	if err == nil || ClassifyError(err) != ErrKindProtectFailed {
		t.Fatalf("protect-failed dial: err=%v kind=%q", err, ClassifyError(err))
	}
	seen := -1
	control = ProtectControl(func(fd int) bool { seen = fd; return true })
	delay, err := TCPPing(context.Background(),
		net.JoinHostPort(host, strconv.Itoa(port)), 2*time.Second, control)
	if err != nil || delay < 0 || seen < 0 {
		t.Fatalf("protected dial: delay=%f err=%v fd=%d", delay, err, seen)
	}
	if ProtectControl(nil) != nil {
		t.Fatal("nil protector should yield nil control")
	}
}
