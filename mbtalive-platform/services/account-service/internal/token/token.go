// Package token mints and verifies this service's own session JWTs. This is
// the trust boundary the whole login flow exists to establish: once an Apple
// or Google identity token is verified once at login, every subsequent
// request carries a token signed by this service, not by Apple/Google -
// downstream verification (this service's own commute endpoints today, any
// other service later) checks against this issuer's key, never the
// providers' directly. RS256 (asymmetric) rather than an HMAC shared secret
// so the public verification key can be handed out (via JWKS) without also
// handing out the ability to mint tokens.
package token

import (
	"crypto/rsa"
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"mbtalive-platform/account-service/internal/jwkutil"
)

const (
	issuerName = "mbtalive-account-service"
	keyID      = "account-service-1"
)

var ErrInvalidToken = errors.New("invalid or expired access token")

// Issuer mints and verifies access tokens. now is injectable so tests can
// exercise expiry deterministically instead of sleeping past a real TTL.
type Issuer struct {
	privateKey *rsa.PrivateKey
	ttl        time.Duration
	now        func() time.Time
}

func NewIssuer(privateKey *rsa.PrivateKey, ttl time.Duration) *Issuer {
	return &Issuer{privateKey: privateKey, ttl: ttl, now: time.Now}
}

// WithClock overrides the clock used for issuance/verification - test-only.
func (i *Issuer) WithClock(now func() time.Time) *Issuer {
	i.now = now
	return i
}

func (i *Issuer) IssueAccessToken(userID string) (string, int, error) {
	now := i.now()
	claims := jwt.RegisteredClaims{
		Subject:   userID,
		Issuer:    issuerName,
		IssuedAt:  jwt.NewNumericDate(now),
		ExpiresAt: jwt.NewNumericDate(now.Add(i.ttl)),
	}
	tok := jwt.NewWithClaims(jwt.SigningMethodRS256, claims)
	tok.Header["kid"] = keyID

	signed, err := tok.SignedString(i.privateKey)
	if err != nil {
		return "", 0, err
	}
	return signed, int(i.ttl.Seconds()), nil
}

func (i *Issuer) VerifyAccessToken(tokenStr string) (string, error) {
	claims := &jwt.RegisteredClaims{}
	parsed, err := jwt.ParseWithClaims(tokenStr, claims, func(t *jwt.Token) (interface{}, error) {
		if _, ok := t.Method.(*jwt.SigningMethodRSA); !ok {
			return nil, errors.New("unexpected signing method")
		}
		return &i.privateKey.PublicKey, nil
	},
		jwt.WithIssuer(issuerName),
		jwt.WithTimeFunc(i.now),
	)
	if err != nil || !parsed.Valid {
		return "", ErrInvalidToken
	}
	if claims.Subject == "" {
		return "", ErrInvalidToken
	}
	return claims.Subject, nil
}

// JWKSHandler serves this issuer's public key so other consumers can verify
// tokens it signs without ever holding the private key. Not consumed by this
// service's own auth middleware (which already holds the key in memory and
// verifies directly) - this exists for future callers.
func (i *Issuer) JWKSHandler() http.HandlerFunc {
	doc := jwkutil.FromRSAPublicKey(&i.privateKey.PublicKey, keyID)
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(doc)
	}
}
