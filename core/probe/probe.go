// Package probe measures node latency: concurrent TCP ping, gaming
// stability bursts (RTT/jitter/loss), and ranking. Real Delay (URLTest
// through the proxy) needs a running sing-box instance; without the engine
// adapter it returns a structured real_delay_unavailable error rather than
// faking a number.
package probe

import (
	"context"
	"errors"
	"fmt"
	"math"
	"net"
	"os"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/Mrzinex/UniGate/core/parser"
)

// Error is a structured probe error.
type Error struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }

// ErrRealDelayUnavailable is returned when no sing-box engine is linked.
var ErrRealDelayUnavailable = &Error{
	Code: "real_delay_unavailable",
	Message: "real delay (URLTest through the proxy) requires the sing-box engine; " +
		"build with tags 'with_singbox with_quic with_wireguard with_utls' or use TCP ping instead",
}

// Result is one node's probe outcome.
type Result struct {
	Name     string  `json:"name"`
	Server   string  `json:"server"`
	Port     int     `json:"port"`
	Protocol string  `json:"protocol"`
	DelayMs  float64 `json:"delay_ms"` // -1 on failure
	Error    string  `json:"error,omitempty"`
	// ErrorKind classifies Error for display: timeout, dns, refused,
	// unreachable, reset, cancelled, protect_failed or other. The app
	// previously labelled every failure "Timeout", which hid DNS and
	// credential failures behind a network-looking message.
	ErrorKind string `json:"error_kind,omitempty"`
}

// Error kinds returned in Result.ErrorKind / Stability.ErrorKind.
const (
	ErrKindTimeout       = "timeout"
	ErrKindDNS           = "dns"
	ErrKindRefused       = "refused"
	ErrKindUnreachable   = "unreachable"
	ErrKindReset         = "reset"
	ErrKindCancelled     = "cancelled"
	ErrKindProtectFailed = "protect_failed"
	ErrKindOther         = "other"
)

// ClassifyError maps a dial/probe error to a stable ErrorKind. It never
// returns the empty string for a non-nil error.
func ClassifyError(err error) string {
	if err == nil {
		return ""
	}
	if errors.Is(err, context.Canceled) {
		return ErrKindCancelled
	}
	if errors.Is(err, context.DeadlineExceeded) ||
		errors.Is(err, os.ErrDeadlineExceeded) {
		return ErrKindTimeout
	}
	var dnsErr *net.DNSError
	if errors.As(err, &dnsErr) {
		if dnsErr.IsTimeout {
			return ErrKindTimeout
		}
		return ErrKindDNS
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		return ErrKindTimeout
	}
	if errors.Is(err, syscall.ECONNREFUSED) {
		return ErrKindRefused
	}
	if errors.Is(err, syscall.EHOSTUNREACH) ||
		errors.Is(err, syscall.ENETUNREACH) ||
		errors.Is(err, syscall.EADDRNOTAVAIL) {
		return ErrKindUnreachable
	}
	if errors.Is(err, syscall.ECONNRESET) || errors.Is(err, syscall.EPIPE) {
		return ErrKindReset
	}
	if errors.Is(err, syscall.ETIMEDOUT) {
		return ErrKindTimeout
	}
	// String fallbacks cover platforms whose errno values differ
	// (Windows WSA* codes) and errors wrapped by sing-box, which
	// flatten the cause chain into text.
	msg := strings.ToLower(err.Error())
	switch {
	case strings.Contains(msg, "protect"):
		return ErrKindProtectFailed
	case strings.Contains(msg, "connection refused"),
		strings.Contains(msg, "actively refused"):
		return ErrKindRefused
	case strings.Contains(msg, "no such host"),
		strings.Contains(msg, "server misbehaving"),
		strings.Contains(msg, "name resolution"),
		strings.Contains(msg, "no network connection"): // Android netd DNS failure text
		return ErrKindDNS
	case strings.Contains(msg, "i/o timeout"),
		strings.Contains(msg, "deadline exceeded"),
		strings.Contains(msg, "timed out"),
		strings.Contains(msg, "timeout"):
		return ErrKindTimeout
	case strings.Contains(msg, "network is unreachable"),
		strings.Contains(msg, "no route to host"),
		strings.Contains(msg, "host is unreachable"):
		return ErrKindUnreachable
	case strings.Contains(msg, "connection reset"),
		strings.Contains(msg, "broken pipe"):
		return ErrKindReset
	case strings.Contains(msg, "context canceled"),
		strings.Contains(msg, "context cancelled"):
		return ErrKindCancelled
	}
	return ErrKindOther
}

// DialControl is a net.Dialer Control hook. On Android the bridge
// supplies one that calls VpnService.protect on the probe socket:
// without it, a probe issued while the VPN is up is routed into the
// TUN (unless the app package is excluded from the VPN) and dies
// there, reporting a timeout for a healthy node.
type DialControl func(network, address string, c syscall.RawConn) error

// ProtectControl adapts a socket protector (fd -> protected) to a
// DialControl. A false return aborts the dial with a protect error
// instead of silently looping into the tunnel.
func ProtectControl(protect func(fd int) bool) DialControl {
	if protect == nil {
		return nil
	}
	return func(_, _ string, c syscall.RawConn) error {
		var protectErr error
		err := c.Control(func(fd uintptr) {
			if !protect(int(fd)) {
				protectErr = fmt.Errorf("socket protect failed for fd %d", fd)
			}
		})
		if err != nil {
			return err
		}
		return protectErr
	}
}

// TCPPing measures one TCP connect to addr, returning elapsed
// milliseconds. control may be nil; see DialControl.
func TCPPing(ctx context.Context, addr string, timeout time.Duration, control DialControl) (float64, error) {
	if timeout <= 0 {
		timeout = 5 * time.Second
	}
	dialer := net.Dialer{Timeout: timeout, Control: control}
	start := time.Now()
	conn, err := dialer.DialContext(ctx, "tcp", addr)
	if err != nil {
		return -1, err
	}
	elapsed := time.Since(start)
	conn.Close()
	return float64(elapsed.Microseconds()) / 1000.0, nil
}

// PingNodes TCP-pings all nodes concurrently (bounded), preserving order.
// UDP-native protocols (hysteria2/tuic/wireguard) are still TCP-pinged at
// their server port as a reachability/latency proxy; many such servers do
// not listen on TCP, in which case DelayMs is -1 and Error explains why —
// use Real Delay for those when the engine is linked.
func PingNodes(ctx context.Context, nodes []parser.Node, timeout time.Duration, concurrency int, control DialControl) []Result {
	if concurrency <= 0 {
		concurrency = 16
	}
	results := make([]Result, len(nodes))
	sem := make(chan struct{}, concurrency)
	var wg sync.WaitGroup
	for i, node := range nodes {
		wg.Add(1)
		go func(i int, node parser.Node) {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
				defer func() { <-sem }()
			case <-ctx.Done():
				results[i] = resultFor(node, -1, ctx.Err())
				return
			}
			delay, err := TCPPing(ctx, node.Hydrated().Addr(), timeout, control)
			results[i] = resultFor(node, delay, err)
		}(i, node)
	}
	wg.Wait()
	return results
}

func resultFor(node parser.Node, delay float64, err error) Result {
	r := Result{
		Name: node.Name, Server: node.Server, Port: node.Port,
		Protocol: string(node.Protocol), DelayMs: delay,
	}
	if err != nil {
		r.DelayMs = -1
		r.Error = err.Error()
		r.ErrorKind = ClassifyError(err)
	}
	return r
}

// Sample is one burst probe attempt.
type Sample struct {
	RTTms float64 `json:"rtt_ms"`
	OK    bool    `json:"ok"`
}

// Stability summarises a gaming burst probe.
type Stability struct {
	Name     string  `json:"name,omitempty"`
	Samples  int     `json:"samples"`
	Received int     `json:"received"`
	AvgRTTms float64 `json:"avg_rtt_ms"`
	MinRTTms float64 `json:"min_rtt_ms"`
	MaxRTTms float64 `json:"max_rtt_ms"`
	JitterMs float64 `json:"jitter_ms"` // mean absolute difference of consecutive RTTs
	LossPct  float64 `json:"loss_pct"`  // 0-100
	StdDevMs float64 `json:"stddev_ms"`
	Score    float64 `json:"score"` // lower is better; see RankGaming
	// ErrorKind classifies the last failed sample when nothing was
	// received (see Result.ErrorKind); empty when probes succeeded.
	ErrorKind string `json:"error_kind,omitempty"`
}

// ComputeStability is the pure math core of the gaming probe, unit-tested
// independently of any network.
func ComputeStability(samples []Sample) Stability {
	st := Stability{Samples: len(samples), AvgRTTms: -1, MinRTTms: -1, MaxRTTms: -1}
	if len(samples) == 0 {
		st.LossPct = 100
		st.Score = math.Inf(1)
		return st
	}
	var rtts []float64
	for _, s := range samples {
		if s.OK {
			rtts = append(rtts, s.RTTms)
		}
	}
	st.Received = len(rtts)
	st.LossPct = float64(len(samples)-len(rtts)) / float64(len(samples)) * 100
	if len(rtts) == 0 {
		st.Score = math.Inf(1)
		return st
	}
	sum, min, max := 0.0, rtts[0], rtts[0]
	for _, r := range rtts {
		sum += r
		if r < min {
			min = r
		}
		if r > max {
			max = r
		}
	}
	st.AvgRTTms = sum / float64(len(rtts))
	st.MinRTTms = min
	st.MaxRTTms = max
	if len(rtts) > 1 {
		jitterSum := 0.0
		for i := 1; i < len(rtts); i++ {
			jitterSum += math.Abs(rtts[i] - rtts[i-1])
		}
		st.JitterMs = jitterSum / float64(len(rtts)-1)
		varSq := 0.0
		for _, r := range rtts {
			varSq += (r - st.AvgRTTms) * (r - st.AvgRTTms)
		}
		st.StdDevMs = math.Sqrt(varSq / float64(len(rtts)))
	}
	// Score weights loss heaviest, then jitter, then RTT (gaming priority).
	st.Score = st.LossPct*100 + st.JitterMs*5 + st.AvgRTTms
	return st
}

// GamingProbe bursts count TCP connects to the node, interval apart, and
// summarises RTT/jitter/loss. Defaults: 20 samples, 100ms interval, 2s timeout.
func GamingProbe(ctx context.Context, node parser.Node, count int, interval, timeout time.Duration, control DialControl) Stability {
	if count <= 0 {
		count = 20
	}
	if interval < 0 {
		interval = 100 * time.Millisecond
	}
	if timeout <= 0 {
		timeout = 2 * time.Second
	}
	node = node.Hydrated()
	samples := make([]Sample, 0, count)
	var lastErr error
	for i := 0; i < count; i++ {
		if i > 0 && interval > 0 {
			select {
			case <-ctx.Done():
				st := ComputeStability(samples)
				st.Name = node.Name
				return st
			case <-time.After(interval):
			}
		}
		delay, err := TCPPing(ctx, node.Addr(), timeout, control)
		if err != nil {
			lastErr = err
		}
		samples = append(samples, Sample{RTTms: delay, OK: err == nil})
	}
	st := ComputeStability(samples)
	st.Name = node.Name
	if st.Received == 0 && lastErr != nil {
		st.ErrorKind = ClassifyError(lastErr)
	}
	return st
}

// RankGaming sorts stability results best-first for gaming: packet loss,
// then jitter, then average RTT. Input order is preserved for ties; the
// input slice is not modified.
func RankGaming(results []Stability) []Stability {
	out := append([]Stability(nil), results...)
	sort.SliceStable(out, func(i, j int) bool {
		a, b := out[i], out[j]
		if a.LossPct != b.LossPct {
			return a.LossPct < b.LossPct
		}
		if a.JitterMs != b.JitterMs {
			return a.JitterMs < b.JitterMs
		}
		// -1 (no samples) sorts last.
		ar, br := a.AvgRTTms, b.AvgRTTms
		if ar < 0 {
			ar = math.Inf(1)
		}
		if br < 0 {
			br = math.Inf(1)
		}
		return ar < br
	})
	return out
}

// RankByDelay sorts ping results fastest-first, failures last.
func RankByDelay(results []Result) []Result {
	out := append([]Result(nil), results...)
	sort.SliceStable(out, func(i, j int) bool {
		a, b := out[i].DelayMs, out[j].DelayMs
		if a < 0 {
			a = math.Inf(1)
		}
		if b < 0 {
			b = math.Inf(1)
		}
		return a < b
	})
	return out
}

// RealDelayer is implemented by the sing-box engine adapter.
type RealDelayer interface {
	RealDelay(ctx context.Context, node parser.Node, url string) (int64, error)
}

// DefaultRealDelayURL is the generate_204 endpoint used for URLTest.
const DefaultRealDelayURL = "https://www.gstatic.com/generate_204"

// RealDelay measures true through-proxy delay via delayer. With a nil
// delayer (engine not linked) it returns ErrRealDelayUnavailable — never a
// fabricated value.
func RealDelay(ctx context.Context, delayer RealDelayer, node parser.Node, url string) (int64, error) {
	if delayer == nil {
		return -1, ErrRealDelayUnavailable
	}
	if url == "" {
		url = DefaultRealDelayURL
	}
	ms, err := delayer.RealDelay(ctx, node, url)
	if err != nil {
		return -1, fmt.Errorf("real delay probe failed: %w", err)
	}
	return ms, nil
}
