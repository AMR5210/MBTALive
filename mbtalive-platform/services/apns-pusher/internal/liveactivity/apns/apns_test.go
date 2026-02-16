package apns

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"
)

func testLogger() *slog.Logger { return slog.New(slog.NewTextHandler(io.Discard, nil)) }

func TestParseP8RoundTrip(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	pemBytes := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})

	parsed, err := parseP8(pemBytes)
	if err != nil {
		t.Fatalf("parseP8 rejected a valid PKCS#8 EC key: %v", err)
	}
	if parsed.D.Cmp(key.D) != 0 {
		t.Fatal("parseP8 returned a different key")
	}
}

func TestParseP8RejectsGarbage(t *testing.T) {
	if _, err := parseP8([]byte("not a pem key")); err == nil {
		t.Fatal("parseP8 should reject non-PEM input")
	}
}

func TestDryRunClientDoesNotError(t *testing.T) {
	c, err := New(Config{BundleID: "personal.MBTALive"}, testLogger())
	if err != nil {
		t.Fatalf("New with no key should succeed (dry-run): %v", err)
	}
	if !c.DryRun() {
		t.Fatal("client with no key should be in dry-run mode")
	}
	if err := c.PushUpdate(context.Background(), "devtoken", map[string]any{"arrivals": []any{}}, 5*time.Minute); err != nil {
		t.Fatalf("dry-run PushUpdate should not error: %v", err)
	}
}

func TestBearerSignsAndCaches(t *testing.T) {
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	c := &Client{cfg: Config{KeyID: "ABC1234567", TeamID: "TEAM123456"}, key: key, logger: testLogger()}

	tok1, err := c.bearer()
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(tok1, ".") != 2 {
		t.Fatalf("expected a 3-part JWS, got %q", tok1)
	}
	tok2, _ := c.bearer()
	if tok1 != tok2 {
		t.Fatal("bearer should cache the token within the refresh window")
	}
}

func TestUpdatePayloadShape(t *testing.T) {
	p := payload{APS: apsUpdate{
		Timestamp:    1690000000,
		Event:        "update",
		ContentState: map[string]any{"arrivals": []any{}, "updatedAt": 1690000000},
		StaleDate:    1690000300,
	}}
	b, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	var round map[string]map[string]any
	if err := json.Unmarshal(b, &round); err != nil {
		t.Fatal(err)
	}
	aps := round["aps"]
	if aps["event"] != "update" {
		t.Fatalf("event = %v, want update", aps["event"])
	}
	if _, ok := aps["content-state"]; !ok {
		t.Fatal("payload missing content-state")
	}
	if _, ok := aps["stale-date"]; !ok {
		t.Fatal("update payload should carry a stale-date")
	}
	if _, ok := aps["dismissal-date"]; ok {
		t.Fatal("update payload should not carry a dismissal-date")
	}
}
