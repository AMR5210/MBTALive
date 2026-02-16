// Package apns sends ActivityKit Live Activity updates to Apple Push
// Notification service over HTTP/2, authenticated with a token-based (.p8)
// auth key.
//
// Dry-run: if no auth key is configured the client still constructs and logs
// every push instead of sending it. That keeps the whole service runnable and
// unit-testable without an Apple key - drop the key in (see the platform's
// Vault wiring) to actually deliver.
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

// Config carries the token-based auth material. If KeyPath is empty the client
// is in dry-run mode.
type Config struct {
	KeyPath  string
	KeyID    string
	TeamID   string
	BundleID string
	Host     string // api.push.apple.com or api.sandbox.push.apple.com
}

type Client struct {
	cfg    Config
	logger *slog.Logger
	http   *http.Client
	key    *ecdsa.PrivateKey // nil in dry-run mode

	mu      sync.Mutex
	token   string
	tokenAt time.Time
	topic   string
	dryRun  bool
}

// New builds a client. It returns an error only for a genuinely malformed key;
// a missing key (KeyPath == "") is not an error - it yields a dry-run client.
func New(cfg Config, logger *slog.Logger) (*Client, error) {
	c := &Client{
		cfg:    cfg,
		logger: logger,
		http:   &http.Client{Timeout: 10 * time.Second},
		topic:  cfg.BundleID + ".push-type.liveactivity",
	}

	if cfg.KeyPath == "" {
		c.dryRun = true
		logger.Warn("APNs auth key not configured - running in dry-run mode (updates logged, not sent)")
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

// bearer returns a cached provider JWT, minting a fresh one if the current one
// is older than 40 minutes (Apple rejects tokens older than 60, and requires
// they not be re-minted more than once every 20).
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

// apsUpdate is the "aps" dictionary for a Live Activity update push.
type apsUpdate struct {
	Timestamp     int64  `json:"timestamp"`
	Event         string `json:"event"` // "update" or "end"
	ContentState  any    `json:"content-state"`
	StaleDate     int64  `json:"stale-date,omitempty"`
	DismissalDate int64  `json:"dismissal-date,omitempty"`
}

type payload struct {
	APS apsUpdate `json:"aps"`
}

// PushUpdate sends an "update" event carrying the given content-state.
func (c *Client) PushUpdate(ctx context.Context, deviceToken string, contentState any, staleAfter time.Duration) error {
	now := time.Now()
	p := payload{APS: apsUpdate{
		Timestamp:    now.Unix(),
		Event:        "update",
		ContentState: contentState,
		StaleDate:    now.Add(staleAfter).Unix(),
	}}
	return c.send(ctx, deviceToken, p)
}

// PushEnd sends an "end" event, dismissing the activity immediately.
func (c *Client) PushEnd(ctx context.Context, deviceToken string, contentState any) error {
	now := time.Now()
	p := payload{APS: apsUpdate{
		Timestamp:     now.Unix(),
		Event:         "end",
		ContentState:  contentState,
		DismissalDate: now.Unix(),
	}}
	return c.send(ctx, deviceToken, p)
}

func (c *Client) send(ctx context.Context, deviceToken string, p payload) error {
	body, err := json.Marshal(p)
	if err != nil {
		return err
	}

	if c.dryRun {
		c.logger.Info("APNs dry-run push", "event", p.APS.Event, "device", truncate(deviceToken), "body", string(body))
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
	req.Header.Set("apns-topic", c.topic)
	req.Header.Set("apns-push-type", "liveactivity")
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

func truncate(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:12] + "…"
}
