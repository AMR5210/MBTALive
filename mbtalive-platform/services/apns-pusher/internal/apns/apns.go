// Package apns sends standard alert notifications to Apple Push Notification
// service over HTTP/2, authenticated with a token-based (.p8) auth key.
// Mirrors the Live Activity apns client's auth and dry-run design
// (internal/liveactivity/apns), but sends a normal user-facing alert push
// (title/subtitle/body) rather than a content-state update.
//
// Dry-run: if no auth key is configured the client still constructs and logs
// every push instead of sending it, so the whole service is runnable and
// testable without an Apple key (which needs the paid Apple Developer
// Program). Drop the key in to actually deliver.
package apns

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

type Config struct {
	KeyPath  string
	KeyID    string
	TeamID   string
	BundleID string
	Host     string // api.push.apple.com or api.sandbox.push.apple.com
}

// Alert is the user-facing content of a push.
type Alert struct {
	Title    string
	Subtitle string
	Body     string
}

type Client struct {
	cfg    Config
	logger *slog.Logger
	http   *http.Client
	key    *ecdsa.PrivateKey // nil in dry-run mode

	mu      sync.Mutex
	token   string
	tokenAt time.Time
	dryRun  bool
}

// New builds a client. A missing key (KeyPath == "") is not an error - it
// yields a dry-run client; only a malformed key errors.
func New(cfg Config, logger *slog.Logger) (*Client, error) {
	c := &Client{
		cfg:    cfg,
		logger: logger,
		http:   &http.Client{Timeout: 10 * time.Second},
	}
	if cfg.KeyPath == "" {
		c.dryRun = true
		logger.Warn("APNs auth key not configured - running in DRY-RUN mode (pushes logged, not sent)")
		return c, nil
	}
	pemBytes, err := os.ReadFile(cfg.KeyPath)
	if err != nil {
		return nil, fmt.Errorf("read APNs key: %w", err)
	}
	key, err := parseP8(pemBytes)
	if err != nil {
		return nil, err
	}
	c.key = key
	return c, nil
}

func (c *Client) DryRun() bool { return c.dryRun }

// BuildPayload marshals the APNs JSON body for an alert. Exported so the wire
// contract is unit-testable without sending anything.
func BuildPayload(a Alert, routeID string) ([]byte, error) {
	alert := map[string]any{"title": a.Title, "body": a.Body}
	if a.Subtitle != "" {
		alert["subtitle"] = a.Subtitle
	}
	return json.Marshal(map[string]any{
		"aps": map[string]any{
			"alert": alert,
			"sound": "default",
		},
		// Custom key so a tap can deep-link into the right line's arrivals.
		"route_id": routeID,
	})
}

// PushAlert sends (or, in dry-run, logs) one alert push to a device token.
func (c *Client) PushAlert(ctx context.Context, deviceToken, userID, routeID string, a Alert) error {
	body, err := BuildPayload(a, routeID)
	if err != nil {
		return err
	}

	if c.dryRun {
		c.logger.Info("APNs dry-run push",
			"user", userID, "device", truncate(deviceToken),
			"title", a.Title, "body", a.Body, "payload", string(body))
		return nil
	}

	bearer, err := c.bearer()
	if err != nil {
		return err
	}
	url := fmt.Sprintf("https://%s/3/device/%s", c.cfg.Host, deviceToken)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("authorization", "bearer "+bearer)
	req.Header.Set("apns-topic", c.cfg.BundleID)
	req.Header.Set("apns-push-type", "alert")
	req.Header.Set("apns-priority", "10")

	resp, err := c.http.Do(req)
	if err != nil {
		return fmt.Errorf("apns request: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return fmt.Errorf("apns returned %d: %s", resp.StatusCode, bytes.TrimSpace(msg))
	}
	return nil
}

// parseP8 parses Apple's .p8 auth key: a PEM-wrapped PKCS#8 EC private key.
func parseP8(pemBytes []byte) (*ecdsa.PrivateKey, error) {
	block, _ := pem.Decode(pemBytes)
	if block == nil {
		return nil, errors.New("APNs key is not valid PEM")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("parse PKCS#8 key: %w", err)
	}
	key, ok := parsed.(*ecdsa.PrivateKey)
	if !ok {
		return nil, fmt.Errorf("APNs key is %T, want *ecdsa.PrivateKey", parsed)
	}
	return key, nil
}

// bearer returns a cached provider JWT, minting a fresh one if older than 40
// minutes (Apple rejects tokens older than 60 and requires >20min between mints).
func (c *Client) bearer() (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.token != "" && time.Since(c.tokenAt) < 40*time.Minute {
		return c.token, nil
	}
	tok := jwt.NewWithClaims(jwt.SigningMethodES256, jwt.MapClaims{
		"iss": c.cfg.TeamID,
		"iat": time.Now().Unix(),
	})
	tok.Header["kid"] = c.cfg.KeyID
	signed, err := tok.SignedString(c.key)
	if err != nil {
		return "", fmt.Errorf("sign APNs JWT: %w", err)
	}
	c.token = signed
	c.tokenAt = time.Now()
	return signed, nil
}

func truncate(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:12] + "…"
}
