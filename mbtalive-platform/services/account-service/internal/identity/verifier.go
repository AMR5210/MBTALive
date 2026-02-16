// Package identity verifies the identity tokens Apple's and Google's native
// sign-in SDKs hand the iOS app directly (no OAuth redirect - see
// account-service/README.md for why a redirect-based broker like Hydra/Dex
// doesn't fit a native "Sign in with Apple" button). Verification means:
// the token is signed by a key the provider actually publishes, it hasn't
// expired, and its audience matches this app - not just that it decodes.
package identity

import (
	"context"
	"errors"
	"fmt"

	"github.com/MicahParks/keyfunc/v3"
	"github.com/golang-jwt/jwt/v5"

	"mbtalive-platform/account-service/internal/account"
)

// Verifier checks a provider's identity tokens against that provider's own
// published JWKS, refreshed automatically in the background by keyfunc
// rather than fetched fresh per request. Implements account.ProviderVerifier.
type Verifier struct {
	keyfunc  keyfunc.Keyfunc
	issuer   string
	audience string
}

// NewVerifier fetches jwksURL once to prime the key cache; keyfunc refreshes
// it in the background afterward. Returns an error if the initial fetch
// fails, since a verifier that can never validate anything is worse than
// failing loudly at startup.
func NewVerifier(ctx context.Context, jwksURL, issuer, audience string) (*Verifier, error) {
	kf, err := keyfunc.NewDefaultCtx(ctx, []string{jwksURL})
	if err != nil {
		return nil, fmt.Errorf("fetching JWKS from %s: %w", jwksURL, err)
	}
	return &Verifier{keyfunc: kf, issuer: issuer, audience: audience}, nil
}

func (v *Verifier) Verify(ctx context.Context, tokenStr string) (account.Identity, error) {
	claims := jwt.MapClaims{}
	_, err := jwt.ParseWithClaims(tokenStr, claims, v.keyfunc.Keyfunc,
		jwt.WithIssuer(v.issuer),
		jwt.WithAudience(v.audience),
	)
	if err != nil {
		return account.Identity{}, fmt.Errorf("invalid identity token: %w", err)
	}

	sub, _ := claims["sub"].(string)
	if sub == "" {
		return account.Identity{}, errors.New("identity token missing sub claim")
	}
	email, _ := claims["email"].(string)
	return account.Identity{Subject: sub, Email: email}, nil
}
