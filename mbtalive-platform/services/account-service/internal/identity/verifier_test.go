package identity

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"mbtalive-platform/account-service/internal/jwkutil"
)

const testKid = "test-key-1"

// fakeProviderServer stands in for Apple's/Google's JWKS endpoint: same
// document shape (via the shared jwkutil marshaller), a key this test
// generates and controls, so signature/issuer/audience/expiry enforcement is
// exercised against a real verification path rather than a mocked-out one.
func fakeProviderServer(t *testing.T, pub *rsa.PublicKey) *httptest.Server {
	t.Helper()
	doc := jwkutil.FromRSAPublicKey(pub, testKid)
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(doc)
	}))
}

func signTestToken(t *testing.T, priv *rsa.PrivateKey, claims jwt.MapClaims) string {
	t.Helper()
	tok := jwt.NewWithClaims(jwt.SigningMethodRS256, claims)
	tok.Header["kid"] = testKid
	signed, err := tok.SignedString(priv)
	if err != nil {
		t.Fatalf("failed to sign test token: %v", err)
	}
	return signed
}

func TestVerifierAcceptsValidToken(t *testing.T) {
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatalf("failed to generate test key: %v", err)
	}
	srv := fakeProviderServer(t, &priv.PublicKey)
	defer srv.Close()

	ctx := context.Background()
	v, err := NewVerifier(ctx, srv.URL, "https://issuer.example.com", "test-client-id")
	if err != nil {
		t.Fatalf("NewVerifier failed: %v", err)
	}

	tok := signTestToken(t, priv, jwt.MapClaims{
		"iss":   "https://issuer.example.com",
		"aud":   "test-client-id",
		"sub":   "provider-user-123",
		"email": "rider@example.com",
		"exp":   time.Now().Add(time.Hour).Unix(),
	})

	id, err := v.Verify(ctx, tok)
	if err != nil {
		t.Fatalf("expected valid token to verify, got: %v", err)
	}
	if id.Subject != "provider-user-123" || id.Email != "rider@example.com" {
		t.Fatalf("unexpected identity: %+v", id)
	}
}

func TestVerifierRejectsWrongAudience(t *testing.T) {
	priv, _ := rsa.GenerateKey(rand.Reader, 2048)
	srv := fakeProviderServer(t, &priv.PublicKey)
	defer srv.Close()

	ctx := context.Background()
	v, err := NewVerifier(ctx, srv.URL, "https://issuer.example.com", "test-client-id")
	if err != nil {
		t.Fatalf("NewVerifier failed: %v", err)
	}

	tok := signTestToken(t, priv, jwt.MapClaims{
		"iss": "https://issuer.example.com",
		"aud": "some-other-app",
		"sub": "provider-user-123",
		"exp": time.Now().Add(time.Hour).Unix(),
	})

	if _, err := v.Verify(ctx, tok); err == nil {
		t.Fatal("expected wrong-audience token to be rejected")
	}
}

func TestVerifierRejectsWrongIssuer(t *testing.T) {
	priv, _ := rsa.GenerateKey(rand.Reader, 2048)
	srv := fakeProviderServer(t, &priv.PublicKey)
	defer srv.Close()

	ctx := context.Background()
	v, err := NewVerifier(ctx, srv.URL, "https://issuer.example.com", "test-client-id")
	if err != nil {
		t.Fatalf("NewVerifier failed: %v", err)
	}

	tok := signTestToken(t, priv, jwt.MapClaims{
		"iss": "https://attacker.example.com",
		"aud": "test-client-id",
		"sub": "provider-user-123",
		"exp": time.Now().Add(time.Hour).Unix(),
	})

	if _, err := v.Verify(ctx, tok); err == nil {
		t.Fatal("expected wrong-issuer token to be rejected")
	}
}

func TestVerifierRejectsExpiredToken(t *testing.T) {
	priv, _ := rsa.GenerateKey(rand.Reader, 2048)
	srv := fakeProviderServer(t, &priv.PublicKey)
	defer srv.Close()

	ctx := context.Background()
	v, err := NewVerifier(ctx, srv.URL, "https://issuer.example.com", "test-client-id")
	if err != nil {
		t.Fatalf("NewVerifier failed: %v", err)
	}

	tok := signTestToken(t, priv, jwt.MapClaims{
		"iss": "https://issuer.example.com",
		"aud": "test-client-id",
		"sub": "provider-user-123",
		"exp": time.Now().Add(-time.Hour).Unix(),
	})

	if _, err := v.Verify(ctx, tok); err == nil {
		t.Fatal("expected expired token to be rejected")
	}
}

func TestVerifierRejectsTokenSignedByUnknownKey(t *testing.T) {
	priv, _ := rsa.GenerateKey(rand.Reader, 2048)
	srv := fakeProviderServer(t, &priv.PublicKey)
	defer srv.Close()

	ctx := context.Background()
	v, err := NewVerifier(ctx, srv.URL, "https://issuer.example.com", "test-client-id")
	if err != nil {
		t.Fatalf("NewVerifier failed: %v", err)
	}

	attacker, _ := rsa.GenerateKey(rand.Reader, 2048)
	tok := signTestToken(t, attacker, jwt.MapClaims{
		"iss": "https://issuer.example.com",
		"aud": "test-client-id",
		"sub": "provider-user-123",
		"exp": time.Now().Add(time.Hour).Unix(),
	})

	if _, err := v.Verify(ctx, tok); err == nil {
		t.Fatal("expected token signed by an unpublished key to be rejected")
	}
}

func TestVerifierRejectsMissingSubject(t *testing.T) {
	priv, _ := rsa.GenerateKey(rand.Reader, 2048)
	srv := fakeProviderServer(t, &priv.PublicKey)
	defer srv.Close()

	ctx := context.Background()
	v, err := NewVerifier(ctx, srv.URL, "https://issuer.example.com", "test-client-id")
	if err != nil {
		t.Fatalf("NewVerifier failed: %v", err)
	}

	tok := signTestToken(t, priv, jwt.MapClaims{
		"iss": "https://issuer.example.com",
		"aud": "test-client-id",
		"exp": time.Now().Add(time.Hour).Unix(),
	})

	if _, err := v.Verify(ctx, tok); err == nil {
		t.Fatal("expected token with no sub claim to be rejected")
	}
}
