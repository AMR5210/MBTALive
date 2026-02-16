package token

import (
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"net/http/httptest"
	"testing"
	"time"
)

func testKey(t *testing.T) *rsa.PrivateKey {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatalf("failed to generate test key: %v", err)
	}
	return key
}

func TestIssueAndVerifyRoundTrip(t *testing.T) {
	issuer := NewIssuer(testKey(t), time.Hour)

	tok, expiresIn, err := issuer.IssueAccessToken("user-123")
	if err != nil {
		t.Fatalf("issue failed: %v", err)
	}
	if expiresIn != 3600 {
		t.Fatalf("expected expires_in 3600, got %d", expiresIn)
	}

	userID, err := issuer.VerifyAccessToken(tok)
	if err != nil {
		t.Fatalf("verify failed: %v", err)
	}
	if userID != "user-123" {
		t.Fatalf("expected user-123, got %q", userID)
	}
}

func TestVerifyRejectsExpiredToken(t *testing.T) {
	start := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	clock := start
	issuer := NewIssuer(testKey(t), time.Minute).WithClock(func() time.Time { return clock })

	tok, _, err := issuer.IssueAccessToken("user-123")
	if err != nil {
		t.Fatalf("issue failed: %v", err)
	}

	clock = start.Add(2 * time.Minute) // past the 1-minute TTL
	if _, err := issuer.VerifyAccessToken(tok); err == nil {
		t.Fatal("expected expired token to be rejected")
	}
}

func TestVerifyRejectsTokenFromDifferentKey(t *testing.T) {
	issuerA := NewIssuer(testKey(t), time.Hour)
	issuerB := NewIssuer(testKey(t), time.Hour)

	tok, _, err := issuerA.IssueAccessToken("user-123")
	if err != nil {
		t.Fatalf("issue failed: %v", err)
	}
	if _, err := issuerB.VerifyAccessToken(tok); err == nil {
		t.Fatal("expected token signed by a different key to be rejected")
	}
}

func TestVerifyRejectsGarbage(t *testing.T) {
	issuer := NewIssuer(testKey(t), time.Hour)
	if _, err := issuer.VerifyAccessToken("not-a-jwt"); err == nil {
		t.Fatal("expected garbage input to be rejected")
	}
}

func TestJWKSHandlerServesPublicKey(t *testing.T) {
	key := testKey(t)
	issuer := NewIssuer(key, time.Hour)

	req := httptest.NewRequest("GET", "/.well-known/jwks.json", nil)
	rec := httptest.NewRecorder()
	issuer.JWKSHandler()(rec, req)

	var doc struct {
		Keys []struct {
			Kid string `json:"kid"`
			Kty string `json:"kty"`
			N   string `json:"n"`
			E   string `json:"e"`
		} `json:"keys"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &doc); err != nil {
		t.Fatalf("failed to decode JWKS response: %v", err)
	}
	if len(doc.Keys) != 1 {
		t.Fatalf("expected exactly 1 key, got %d", len(doc.Keys))
	}
	if doc.Keys[0].Kty != "RSA" || doc.Keys[0].N == "" || doc.Keys[0].E == "" {
		t.Fatalf("unexpected JWKS key shape: %+v", doc.Keys[0])
	}
}
