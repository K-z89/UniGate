package parser

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// UserAgent sent when fetching subscriptions. Deliberately plain: some panels
// serve different formats per client, and UniGate parses all of them.
const UserAgent = "UniGate/0.1.0"

// FetchOptions customises FetchSubscription (mainly for tests).
type FetchOptions struct {
	HTTPClient *http.Client
	UserAgent  string
}

// FetchSubscription downloads a subscription URL and parses the body
// (base64 URI list, raw URIs, Clash YAML or sing-box JSON), extracting
// subscription-userinfo / profile-title / profile-update-interval /
// support-url / profile-web-page-url headers into Result.Subscription.
func FetchSubscription(ctx context.Context, rawURL string, opts *FetchOptions) (Result, error) {
	u, err := url.Parse(rawURL)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return Result{}, errf("invalid_subscription_url", "subscription URL must be http(s) with a host")
	}
	client := &http.Client{Timeout: 30 * time.Second}
	ua := UserAgent
	if opts != nil {
		if opts.HTTPClient != nil {
			client = opts.HTTPClient
		}
		if opts.UserAgent != "" {
			ua = opts.UserAgent
		}
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return Result{}, errf("invalid_subscription_url", "%v", err)
	}
	req.Header.Set("User-Agent", ua)
	req.Header.Set("Accept", "*/*")

	resp, err := client.Do(req)
	if err != nil {
		return Result{}, errf("subscription_fetch_failed", "fetch failed: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return Result{}, errf("subscription_fetch_failed", "server returned HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, MaxImportSize+1))
	if err != nil {
		return Result{}, errf("subscription_fetch_failed", "reading body: %v", err)
	}
	if len(body) > MaxImportSize {
		return Result{}, errf("import_too_large", "subscription body exceeds %d bytes", MaxImportSize)
	}

	meta := ParseSubscriptionHeaders(resp.Header)
	meta.URL = rawURL
	if meta.Title == "" {
		meta.Title = titleFromContentDisposition(resp.Header.Get("Content-Disposition"))
	}

	res, err := parseSubscriptionBody(string(body))
	if err != nil {
		return Result{}, err
	}
	res.Subscription = meta
	return res, nil
}

func parseSubscriptionBody(body string) (Result, error) {
	text := strings.TrimSpace(strings.TrimPrefix(body, "\ufeff"))
	if text == "" {
		return Result{}, errf("empty_subscription", "subscription body is empty")
	}
	// A body that is itself a single http(s) line is not a subscription
	// payload; everything else goes through the normal auto-detect, which
	// covers base64 blobs, URI lists, Clash YAML and sing-box JSON.
	res, err := parseText(text, 0)
	if err != nil {
		return Result{}, err
	}
	if res.Kind == KindSubscriptionURL {
		return Result{}, errf("empty_subscription", "subscription body contains only a URL")
	}
	return res, nil
}

// ParseSubscriptionHeaders extracts subscription metadata from HTTP headers.
func ParseSubscriptionHeaders(h http.Header) *SubscriptionMeta {
	meta := &SubscriptionMeta{}
	if info := h.Get("Subscription-Userinfo"); info != "" {
		for _, part := range strings.Split(info, ";") {
			key, value, ok := strings.Cut(strings.TrimSpace(part), "=")
			if !ok {
				continue
			}
			n, err := strconv.ParseInt(strings.TrimSpace(value), 10, 64)
			if err != nil {
				continue
			}
			switch strings.ToLower(strings.TrimSpace(key)) {
			case "upload":
				meta.Upload = n
			case "download":
				meta.Download = n
			case "total":
				meta.Total = n
			case "expire":
				meta.Expire = n
			}
		}
	}
	if title := h.Get("Profile-Title"); title != "" {
		meta.Title = decodeProfileTitle(title)
	}
	if interval := h.Get("Profile-Update-Interval"); interval != "" {
		if n, err := strconv.ParseInt(strings.TrimSpace(interval), 10, 64); err == nil {
			meta.UpdateInterval = n
		}
	}
	meta.SupportURL = h.Get("Support-Url")
	meta.WebPageURL = h.Get("Profile-Web-Page-Url")
	return meta
}

// decodeProfileTitle handles the "base64:<...>" profile-title convention.
func decodeProfileTitle(title string) string {
	title = strings.TrimSpace(title)
	if strings.HasPrefix(strings.ToLower(title), "base64:") {
		if decoded, err := decodeBase64Loose(title[len("base64:"):]); err == nil {
			return strings.TrimSpace(string(decoded))
		}
	}
	return title
}

func titleFromContentDisposition(cd string) string {
	// attachment; filename="My Sub.txt" / filename*=UTF-8''My%20Sub
	for _, part := range strings.Split(cd, ";") {
		part = strings.TrimSpace(part)
		if strings.HasPrefix(strings.ToLower(part), "filename*=") {
			value := part[len("filename*="):]
			if _, rest, ok := strings.Cut(value, "''"); ok {
				if unesc, err := url.PathUnescape(rest); err == nil {
					return stripExt(unesc)
				}
			}
		}
		if strings.HasPrefix(strings.ToLower(part), "filename=") {
			return stripExt(strings.Trim(part[len("filename="):], `"`))
		}
	}
	return ""
}

func stripExt(name string) string {
	name = strings.TrimSpace(name)
	if i := strings.LastIndex(name, "."); i > 0 {
		return name[:i]
	}
	return name
}

// String renders metadata for logs without any secret material.
func (m *SubscriptionMeta) String() string {
	if m == nil {
		return "<nil>"
	}
	return fmt.Sprintf("title=%q upload=%d download=%d total=%d expire=%d",
		m.Title, m.Upload, m.Download, m.Total, m.Expire)
}
