// Package attest implements Apple App Attest verification at the transit-api
// edge - proving a request comes from a genuine build of the real app, which
// is the proportionate guard for an open (login-free) read API. It's opt-in
// (config.AppAttestEnabled); when off, the middleware is a passthrough, so
// local/Simulator dev is unaffected (App Attest is unsupported in the
// Simulator).
//
// Crypto (CBOR attestation object, Apple root-CA chain, nonce extension,
// ECDSA assertion signatures) is delegated to github.com/bas-d/appattest
// rather than hand-rolled - a maintained implementation with the embedded
// Apple App Attest Root CA and its own test vectors.
package attest

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"sync"
	"time"

	"github.com/bas-d/appattest/assertion"
	"github.com/bas-d/appattest/attestation"
	"github.com/bas-d/appattest/utils"
)

var (
	ErrChallenge  = errors.New("unknown or expired challenge")
	ErrUnknownKey = errors.New("unregistered attestation key")
)

type keyRecord struct {
	publicKey []byte
	counter   uint32
}

// Verifier holds the registered attestation keys and the outstanding
// single-use challenges. In-memory is fine for a single replica; a
// multi-replica deployment would move both maps to a shared store (Redis).
type Verifier struct {
	appID        string
	production   bool
	challengeTTL time.Duration

	mu         sync.Mutex
	keys       map[string]keyRecord // base64 keyID -> public key + counter
	challenges map[string]time.Time // challenge -> expiry
}

func NewVerifier(appID string, production bool) *Verifier {
	return &Verifier{
		appID:        appID,
		production:   production,
		challengeTTL: 5 * time.Minute,
		keys:         make(map[string]keyRecord),
		challenges:   make(map[string]time.Time),
	}
}

// issueChallenge mints a single-use, short-lived nonce.
func (v *Verifier) issueChallenge() string {
	b := make([]byte, 32)
	_, _ = rand.Read(b)
	c := base64.StdEncoding.EncodeToString(b)
	v.mu.Lock()
	v.challenges[c] = time.Now().Add(v.challengeTTL)
	v.mu.Unlock()
	return c
}

// consumeChallenge validates and burns a challenge (single use).
func (v *Verifier) consumeChallenge(c string) bool {
	v.mu.Lock()
	defer v.mu.Unlock()
	exp, ok := v.challenges[c]
	if !ok {
		return false
	}
	delete(v.challenges, c)
	return time.Now().Before(exp)
}

// register verifies an attestation and stores the device's public key. The
// client hashed the challenge string as its clientData, so ClientData is the
// raw challenge bytes here.
func (v *Verifier) register(keyID, attestationB64, challenge string) error {
	if !v.consumeChallenge(challenge) {
		return ErrChallenge
	}
	attObj, err := base64.StdEncoding.DecodeString(attestationB64)
	if err != nil {
		return err
	}
	resp := attestation.AuthenticatorAttestationResponse{
		ClientData:        utils.URLEncodedBase64(challenge),
		KeyID:             keyID,
		AttestationObject: utils.URLEncodedBase64(attObj),
	}
	publicKey, _, err := resp.Verify(v.appID, v.production)
	if err != nil {
		return err
	}
	v.mu.Lock()
	v.keys[keyID] = keyRecord{publicKey: publicKey, counter: 0}
	v.mu.Unlock()
	return nil
}

// verifyAssertion checks a per-request assertion signature + counter. The
// client signs the challenge string as its clientData.
func (v *Verifier) verifyAssertion(keyID, assertionB64, challenge string) error {
	if !v.consumeChallenge(challenge) {
		return ErrChallenge
	}
	v.mu.Lock()
	rec, ok := v.keys[keyID]
	v.mu.Unlock()
	if !ok {
		return ErrUnknownKey
	}
	assObj, err := base64.StdEncoding.DecodeString(assertionB64)
	if err != nil {
		return err
	}
	resp := assertion.AuthenticatorAssertionResponse{
		RawClientData:  utils.URLEncodedBase64(challenge),
		ClientDataJSON: assertion.ClientData{Challenge: challenge},
		Assertion:      utils.URLEncodedBase64(assObj),
	}
	newCounter, err := resp.Verify(challenge, v.appID, rec.counter, rec.publicKey)
	if err != nil {
		return err
	}
	v.mu.Lock()
	rec.counter = newCounter
	v.keys[keyID] = rec
	v.mu.Unlock()
	return nil
}

// --- HTTP surface ---

// ChallengeHandler issues a fresh challenge for the client to attest/sign.
func (v *Verifier) ChallengeHandler(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"challenge": v.issueChallenge()})
}

// RegisterHandler verifies a device's initial attestation.
func (v *Verifier) RegisterHandler(w http.ResponseWriter, r *http.Request) {
	var body struct {
		KeyID       string `json:"key_id"`
		Attestation string `json:"attestation"`
		Challenge   string `json:"challenge"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid body"})
		return
	}
	if err := v.register(body.KeyID, body.Attestation, body.Challenge); err != nil {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "attestation rejected"})
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// Middleware gates a handler on a valid per-request assertion. The client
// sends the key id, the assertion, and the challenge it signed as headers.
func (v *Verifier) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		keyID := r.Header.Get("X-Attest-Key-Id")
		assertionB64 := r.Header.Get("X-Attest-Assertion")
		challenge := r.Header.Get("X-Attest-Challenge")
		if keyID == "" || assertionB64 == "" || challenge == "" {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "attestation required"})
			return
		}
		if err := v.verifyAssertion(keyID, assertionB64, challenge); err != nil {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "attestation rejected"})
			return
		}
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}
