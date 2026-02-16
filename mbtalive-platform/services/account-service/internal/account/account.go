// Package account holds this service's dependency-free core - the same "small
// core, thin I/O around it" shape used across the platform (delay-detector's
// Evaluate, insights-api's Handler). It depends only on the Store, TokenIssuer,
// and ProviderVerifier interfaces below, never on Postgres/JWKS/pgx directly,
// so the whole login -> session -> authenticated-commute-CRUD flow is testable
// without a live database or a real Apple/Google request.
package account

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/google/uuid"
)

var (
	ErrNotFound = errors.New("not found")
	ErrConflict = errors.New("id already in use by another user")
)

// Identity is what a verified provider token establishes about the caller.
type Identity struct {
	Subject string
	Email   string
}

// ProviderVerifier verifies a raw identity token from one social provider
// (Apple or Google) and returns the identity it asserts. Implemented by
// internal/identity against each provider's real JWKS; faked in tests.
type ProviderVerifier interface {
	Verify(ctx context.Context, token string) (Identity, error)
}

// TokenIssuer mints and verifies this service's own session access tokens -
// see internal/token for the real RS256 implementation.
type TokenIssuer interface {
	IssueAccessToken(userID string) (token string, expiresIn int, err error)
	VerifyAccessToken(token string) (userID string, err error)
}

type LiveActivityWindow struct {
	StartHour   int   `json:"start_hour"`
	StartMinute int   `json:"start_minute"`
	EndHour     int   `json:"end_hour"`
	EndMinute   int   `json:"end_minute"`
	ActiveDays  []int `json:"active_days"`
}

// Commute mirrors MBTALive/MBTALive/CommuteModel.swift's Commute struct -
// duplicated rather than shared: wire-shape types are small enough to
// duplicate per-boundary instead of forcing a shared dependency between an
// iOS app and a Go service.
type Commute struct {
	ID                  string              `json:"id"`
	Name                string              `json:"name"`
	RouteID             string              `json:"route_id"`
	RouteName           string              `json:"route_name"`
	StopID              string              `json:"stop_id"`
	StopName            string              `json:"stop_name"`
	DirectionID         int                 `json:"direction_id"`
	DirectionName       string              `json:"direction_name"`
	ArrivalHour         int                 `json:"arrival_hour"`
	ArrivalMinute       int                 `json:"arrival_minute"`
	TotalTravelMinutes  int                 `json:"total_travel_minutes"`
	NotifyMinutesBefore int                 `json:"notify_minutes_before"`
	ActiveDays          []int               `json:"active_days"`
	IsEnabled           bool                `json:"is_enabled"`
	LiveActivityWindow  *LiveActivityWindow `json:"live_activity_window,omitempty"`
	// CreatedAt round-trips MBTALive/MBTALive/CommuteModel.swift's
	// dateCreated - CommuteManager.getCommutes() sorts on it locally, so
	// losing it in sync would silently reorder a user's commutes the next
	// time they launch on another device.
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
}

// Store is the persistence this service depends on. Refresh-token handling
// is a single atomic ConsumeRefreshToken rather than separate Lookup+Revoke
// calls: a lookup-then-revoke pair would let two concurrent requests using
// the same stolen/replayed token both read "still valid" before either write
// lands.
type Store interface {
	UpsertUser(ctx context.Context, provider, subject, email string) (userID string, err error)

	SaveRefreshToken(ctx context.Context, tokenHash, userID string, issuedAt, expiresAt time.Time) error
	ConsumeRefreshToken(ctx context.Context, tokenHash string) (userID string, err error)

	ListCommutes(ctx context.Context, userID string) ([]Commute, error)
	// CreateCommute is idempotent when c.ID already belongs to userID (the
	// iOS app generates the commute's UUID on-device, so a retried request
	// must succeed, not conflict) and returns ErrConflict when c.ID belongs
	// to a different user.
	CreateCommute(ctx context.Context, userID string, c Commute) (Commute, error)
	// UpdateCommute and DeleteCommute return ErrNotFound both when the
	// commute doesn't exist and when it belongs to a different user - not
	// distinguishing the two, so this API never confirms another user's
	// data exists.
	UpdateCommute(ctx context.Context, userID string, c Commute) (Commute, error)
	DeleteCommute(ctx context.Context, userID, id string) error
}

type Handler struct {
	store      Store
	tokens     TokenIssuer
	providers  map[string]ProviderVerifier
	refreshTTL time.Duration
	logger     *slog.Logger
	now        func() time.Time
	// publisher is optional: nil disables commute-change publishing (e.g. no
	// Kafka configured). Wired post-construction via SetCommutePublisher.
	publisher CommutePublisher
}

func NewHandler(store Store, tokens TokenIssuer, providers map[string]ProviderVerifier, refreshTTL time.Duration, logger *slog.Logger) *Handler {
	return &Handler{
		store:      store,
		tokens:     tokens,
		providers:  providers,
		refreshTTL: refreshTTL,
		logger:     logger,
		now:        time.Now,
	}
}

func (h *Handler) Routes(mux *http.ServeMux) {
	mux.HandleFunc("POST /v1/auth/apple", h.loginWith("apple"))
	mux.HandleFunc("POST /v1/auth/google", h.loginWith("google"))
	mux.HandleFunc("POST /v1/auth/refresh", h.refresh)
	mux.HandleFunc("POST /v1/auth/logout", h.logout)

	mux.Handle("GET /v1/commutes", h.requireAuth(http.HandlerFunc(h.listCommutes)))
	mux.Handle("POST /v1/commutes", h.requireAuth(http.HandlerFunc(h.createCommute)))
	mux.Handle("PUT /v1/commutes/{id}", h.requireAuth(http.HandlerFunc(h.updateCommute)))
	mux.Handle("DELETE /v1/commutes/{id}", h.requireAuth(http.HandlerFunc(h.deleteCommute)))
}

// ---- Login / session ----

type loginRequest struct {
	Token string `json:"token"`
}

type tokenResponse struct {
	AccessToken  string `json:"access_token"`
	RefreshToken string `json:"refresh_token"`
	ExpiresIn    int    `json:"expires_in"`
}

func (h *Handler) loginWith(provider string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		verifier, ok := h.providers[provider]
		if !ok {
			writeError(w, http.StatusServiceUnavailable, "provider not configured")
			return
		}
		var req loginRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.Token == "" {
			writeError(w, http.StatusBadRequest, "token is required")
			return
		}

		identity, err := verifier.Verify(r.Context(), req.Token)
		if err != nil {
			h.logger.Warn("identity token verification failed", "provider", provider, "err", err)
			writeError(w, http.StatusUnauthorized, "invalid identity token")
			return
		}

		userID, err := h.store.UpsertUser(r.Context(), provider, identity.Subject, identity.Email)
		if err != nil {
			h.logger.Error("upsert user failed", "err", err)
			writeError(w, http.StatusInternalServerError, "login failed")
			return
		}
		h.issueSession(w, r.Context(), userID)
	}
}

type refreshRequest struct {
	RefreshToken string `json:"refresh_token"`
}

func (h *Handler) refresh(w http.ResponseWriter, r *http.Request) {
	var req refreshRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.RefreshToken == "" {
		writeError(w, http.StatusBadRequest, "refresh_token is required")
		return
	}
	userID, err := h.store.ConsumeRefreshToken(r.Context(), hashToken(req.RefreshToken))
	if err != nil {
		writeError(w, http.StatusUnauthorized, "invalid or expired refresh token")
		return
	}
	h.issueSession(w, r.Context(), userID)
}

func (h *Handler) logout(w http.ResponseWriter, r *http.Request) {
	var req refreshRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.RefreshToken == "" {
		writeError(w, http.StatusBadRequest, "refresh_token is required")
		return
	}
	// ConsumeRefreshToken is reused purely for its revoke side effect - logout
	// doesn't need the user_id it returns. Errors are ignored: a refresh token
	// that's already invalid means the goal of "this token no longer works"
	// is already true, so logout succeeds either way.
	_, _ = h.store.ConsumeRefreshToken(r.Context(), hashToken(req.RefreshToken))
	w.WriteHeader(http.StatusNoContent)
}

func (h *Handler) issueSession(w http.ResponseWriter, ctx context.Context, userID string) {
	access, expiresIn, err := h.tokens.IssueAccessToken(userID)
	if err != nil {
		h.logger.Error("issue access token failed", "err", err)
		writeError(w, http.StatusInternalServerError, "login failed")
		return
	}

	raw, err := randomToken()
	if err != nil {
		h.logger.Error("generate refresh token failed", "err", err)
		writeError(w, http.StatusInternalServerError, "login failed")
		return
	}
	now := h.now()
	if err := h.store.SaveRefreshToken(ctx, hashToken(raw), userID, now, now.Add(h.refreshTTL)); err != nil {
		h.logger.Error("save refresh token failed", "err", err)
		writeError(w, http.StatusInternalServerError, "login failed")
		return
	}

	writeJSON(w, http.StatusOK, tokenResponse{AccessToken: access, RefreshToken: raw, ExpiresIn: expiresIn})
}

func randomToken() (string, error) {
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(buf), nil
}

// hashToken is why a refresh token stolen from a database dump (backup,
// misconfigured access, insider) still isn't usable - only the hash is ever
// stored. Plain SHA-256 (not a slow password hash like bcrypt) is correct
// here because the input is a 32-byte CSPRNG value, not a human-chosen
// password - there's no low-entropy space to slow down an attacker guessing
// through.
func hashToken(raw string) string {
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:])
}

// ---- Auth middleware ----

type contextKey string

const userIDContextKey contextKey = "userID"

func (h *Handler) requireAuth(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		const prefix = "Bearer "
		authHeader := r.Header.Get("Authorization")
		if !strings.HasPrefix(authHeader, prefix) {
			writeError(w, http.StatusUnauthorized, "missing bearer token")
			return
		}
		userID, err := h.tokens.VerifyAccessToken(strings.TrimPrefix(authHeader, prefix))
		if err != nil {
			writeError(w, http.StatusUnauthorized, "invalid access token")
			return
		}
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), userIDContextKey, userID)))
	})
}

func userIDFromContext(ctx context.Context) string {
	v, _ := ctx.Value(userIDContextKey).(string)
	return v
}

// ---- Commute CRUD ----

func (h *Handler) listCommutes(w http.ResponseWriter, r *http.Request) {
	userID := userIDFromContext(r.Context())
	commutes, err := h.store.ListCommutes(r.Context(), userID)
	if err != nil {
		h.logger.Error("list commutes failed", "err", err)
		writeError(w, http.StatusInternalServerError, "failed to load commutes")
		return
	}
	if commutes == nil {
		commutes = []Commute{}
	}
	writeJSON(w, http.StatusOK, commutes)
}

func (h *Handler) createCommute(w http.ResponseWriter, r *http.Request) {
	userID := userIDFromContext(r.Context())
	var c Commute
	if err := json.NewDecoder(r.Body).Decode(&c); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body")
		return
	}
	if _, err := uuid.Parse(c.ID); err != nil {
		writeError(w, http.StatusBadRequest, "id must be a valid UUID")
		return
	}
	if err := validateCommute(c); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	c.UpdatedAt = h.now()

	created, err := h.store.CreateCommute(r.Context(), userID, c)
	if err != nil {
		if errors.Is(err, ErrConflict) {
			writeError(w, http.StatusConflict, "id already in use")
			return
		}
		h.logger.Error("create commute failed", "err", err)
		writeError(w, http.StatusInternalServerError, "failed to create commute")
		return
	}
	h.publishCommuteUpsert(r.Context(), userID, created)
	writeJSON(w, http.StatusCreated, created)
}

func (h *Handler) updateCommute(w http.ResponseWriter, r *http.Request) {
	userID := userIDFromContext(r.Context())
	id := r.PathValue("id")
	if _, err := uuid.Parse(id); err != nil {
		writeError(w, http.StatusBadRequest, "id must be a valid UUID")
		return
	}
	var c Commute
	if err := json.NewDecoder(r.Body).Decode(&c); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body")
		return
	}
	c.ID = id
	if err := validateCommute(c); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	c.UpdatedAt = h.now()

	updated, err := h.store.UpdateCommute(r.Context(), userID, c)
	if err != nil {
		if errors.Is(err, ErrNotFound) {
			writeError(w, http.StatusNotFound, "commute not found")
			return
		}
		h.logger.Error("update commute failed", "err", err)
		writeError(w, http.StatusInternalServerError, "failed to update commute")
		return
	}
	h.publishCommuteUpsert(r.Context(), userID, updated)
	writeJSON(w, http.StatusOK, updated)
}

func (h *Handler) deleteCommute(w http.ResponseWriter, r *http.Request) {
	userID := userIDFromContext(r.Context())
	id := r.PathValue("id")
	if _, err := uuid.Parse(id); err != nil {
		writeError(w, http.StatusBadRequest, "id must be a valid UUID")
		return
	}
	if err := h.store.DeleteCommute(r.Context(), userID, id); err != nil {
		if errors.Is(err, ErrNotFound) {
			writeError(w, http.StatusNotFound, "commute not found")
			return
		}
		h.logger.Error("delete commute failed", "err", err)
		writeError(w, http.StatusInternalServerError, "failed to delete commute")
		return
	}
	h.publishCommuteDelete(r.Context(), id)
	w.WriteHeader(http.StatusNoContent)
}

// validateCommute is a pure function - request validation unit-tested
// directly, without an HTTP round-trip, same reasoning as insights-api's
// parseLimit.
func validateCommute(c Commute) error {
	if strings.TrimSpace(c.Name) == "" {
		return errors.New("name is required")
	}
	if strings.TrimSpace(c.RouteID) == "" || strings.TrimSpace(c.StopID) == "" {
		return errors.New("route_id and stop_id are required")
	}
	if c.DirectionID != 0 && c.DirectionID != 1 {
		return errors.New("direction_id must be 0 or 1")
	}
	if c.ArrivalHour < 0 || c.ArrivalHour > 23 {
		return errors.New("arrival_hour must be between 0 and 23")
	}
	if c.ArrivalMinute < 0 || c.ArrivalMinute > 59 {
		return errors.New("arrival_minute must be between 0 and 59")
	}
	if c.TotalTravelMinutes < 0 || c.NotifyMinutesBefore < 0 {
		return errors.New("travel and notify durations must not be negative")
	}
	if len(c.ActiveDays) == 0 {
		return errors.New("active_days must not be empty")
	}
	for _, d := range c.ActiveDays {
		if d < 1 || d > 7 {
			return errors.New("active_days must be between 1 and 7")
		}
	}
	return nil
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

func writeError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"error": message})
}
