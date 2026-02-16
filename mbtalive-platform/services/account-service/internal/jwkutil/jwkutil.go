// Package jwkutil marshals an RSA public key into the standard JWKS shape
// (RFC 7517). Shared by token.Issuer (this service's real, served JWKS) and
// the identity package's tests (a fake JWKS server standing in for
// Apple/Google) so both use one verified encoding instead of two
// hand-written copies that could quietly drift apart.
package jwkutil

import (
	"crypto/rsa"
	"encoding/base64"
	"math/big"
)

type JWK struct {
	Kty string `json:"kty"`
	Kid string `json:"kid"`
	Use string `json:"use"`
	Alg string `json:"alg"`
	N   string `json:"n"`
	E   string `json:"e"`
}

type JWKS struct {
	Keys []JWK `json:"keys"`
}

// FromRSAPublicKey encodes pub as a single-entry JWKS document under kid.
func FromRSAPublicKey(pub *rsa.PublicKey, kid string) JWKS {
	return JWKS{Keys: []JWK{{
		Kty: "RSA",
		Kid: kid,
		Use: "sig",
		Alg: "RS256",
		N:   base64.RawURLEncoding.EncodeToString(pub.N.Bytes()),
		E:   base64.RawURLEncoding.EncodeToString(big.NewInt(int64(pub.E)).Bytes()),
	}}}
}
