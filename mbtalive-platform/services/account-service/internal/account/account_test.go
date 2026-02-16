package account

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/google/uuid"

	"mbtalive-platform/account-service/internal/token"
)

// ---- fakes ----

type fakeVerifier struct {
	identity Identity
	err      error
}

func (f *fakeVerifier) Verify(ctx context.Context, tok string) (Identity, error) {
	return f.identity, f.err
}

type refreshRecord struct {
	userID    string
	expiresAt time.Time
	revoked   bool
}

type fakeStore struct {
	users         map[string]string
	nextUserID    int
	refreshTokens map[string]*refreshRecord
	commutes      map[string]Commute
	commuteOwner  map[string]string
}

func newFakeStore() *fakeStore {
	return &fakeStore{
		users:         map[string]string{},
		refreshTokens: map[string]*refreshRecord{},
		commutes:      map[string]Commute{},
		commuteOwner:  map[string]string{},
	}
}

func (f *fakeStore) UpsertUser(ctx context.Context, provider, subject, email string) (string, error) {
	key := provider + "|" + subject
	if id, ok := f.users[key]; ok {
		return id, nil
	}
	f.nextUserID++
	id := fmt.Sprintf("user-%d", f.nextUserID)
	f.users[key] = id
	return id, nil
}

func (f *fakeStore) SaveRefreshToken(ctx context.Context, tokenHash, userID string, issuedAt, expiresAt time.Time) error {
	f.refreshTokens[tokenHash] = &refreshRecord{userID: userID, expiresAt: expiresAt}
	return nil
}

func (f *fakeStore) ConsumeRefreshToken(ctx context.Context, tokenHash string) (string, error) {
	rec, ok := f.refreshTokens[tokenHash]
	if !ok || rec.revoked || time.Now().After(rec.expiresAt) {
		return "", errors.New("invalid refresh token")
	}
	rec.revoked = true
	return rec.userID, nil
}

func (f *fakeStore) ListCommutes(ctx context.Context, userID string) ([]Commute, error) {
	var result []Commute
	for id, c := range f.commutes {
		if f.commuteOwner[id] == userID {
			result = append(result, c)
		}
	}
	return result, nil
}

func (f *fakeStore) CreateCommute(ctx context.Context, userID string, c Commute) (Commute, error) {
	if owner, exists := f.commuteOwner[c.ID]; exists {
		if owner != userID {
			return Commute{}, ErrConflict
		}
		return f.commutes[c.ID], nil
	}
	f.commuteOwner[c.ID] = userID
	f.commutes[c.ID] = c
	return c, nil
}

func (f *fakeStore) UpdateCommute(ctx context.Context, userID string, c Commute) (Commute, error) {
	owner, exists := f.commuteOwner[c.ID]
	if !exists || owner != userID {
		return Commute{}, ErrNotFound
	}
	f.commutes[c.ID] = c
	return c, nil
}

func (f *fakeStore) DeleteCommute(ctx context.Context, userID, id string) error {
	owner, exists := f.commuteOwner[id]
	if !exists || owner != userID {
		return ErrNotFound
	}
	delete(f.commutes, id)
	delete(f.commuteOwner, id)
	return nil
}

func newTestHandler(t *testing.T, store Store, providers map[string]ProviderVerifier) *http.ServeMux {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatalf("failed to generate test key: %v", err)
	}
	issuer := token.NewIssuer(key, time.Hour)
	h := NewHandler(store, issuer, providers, 30*24*time.Hour, slog.New(slog.NewTextHandler(io.Discard, nil)))
	mux := http.NewServeMux()
	h.Routes(mux)
	return mux
}

func validCommute() Commute {
	return Commute{
		ID:                  uuid.NewString(),
		Name:                "Physics 201",
		RouteID:             "Green-B",
		RouteName:           "Green Line B",
		StopID:              "place-bland",
		StopName:            "Blandford Street",
		DirectionID:         0,
		DirectionName:       "Boston College",
		ArrivalHour:         8,
		ArrivalMinute:       0,
		TotalTravelMinutes:  45,
		NotifyMinutesBefore: 10,
		ActiveDays:          []int{4},
		IsEnabled:           true,
	}
}

func doJSON(t *testing.T, mux *http.ServeMux, method, path, bearer string, body any) *httptest.ResponseRecorder {
	t.Helper()
	var buf bytes.Buffer
	if body != nil {
		if err := json.NewEncoder(&buf).Encode(body); err != nil {
			t.Fatalf("failed to encode request body: %v", err)
		}
	}
	req := httptest.NewRequest(method, path, &buf)
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	return rec
}

// ---- login ----

func TestLoginWithValidTokenIssuesSession(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1", Email: "rider@example.com"}},
	})

	rec := doJSON(t, mux, http.MethodPost, "/v1/auth/apple", "", loginRequest{Token: "provider-token"})
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var resp tokenResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}
	if resp.AccessToken == "" || resp.RefreshToken == "" || resp.ExpiresIn == 0 {
		t.Fatalf("expected populated session tokens, got %+v", resp)
	}
}

func TestLoginWithInvalidProviderTokenReturns401(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{err: errors.New("bad signature")},
	})

	rec := doJSON(t, mux, http.MethodPost, "/v1/auth/apple", "", loginRequest{Token: "garbage"})
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", rec.Code)
	}
}

func TestLoginWithUnconfiguredProviderReturns503(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{})

	rec := doJSON(t, mux, http.MethodPost, "/v1/auth/google", "", loginRequest{Token: "x"})
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected 503, got %d", rec.Code)
	}
}

func TestLoginTwiceWithSameIdentityReturnsSameUser(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
	})

	rec1 := doJSON(t, mux, http.MethodPost, "/v1/auth/apple", "", loginRequest{Token: "t1"})
	var resp1 tokenResponse
	_ = json.Unmarshal(rec1.Body.Bytes(), &resp1)

	// A second login (e.g. reinstall) should resolve to the same commutes,
	// which only holds if both sessions carry the same subject - verified
	// indirectly by creating a commute under session 1 and reading it back
	// under session 2's access token.
	c := validCommute()
	createRec := doJSON(t, mux, http.MethodPost, "/v1/commutes", resp1.AccessToken, c)
	if createRec.Code != http.StatusCreated {
		t.Fatalf("expected 201, got %d: %s", createRec.Code, createRec.Body.String())
	}

	rec2 := doJSON(t, mux, http.MethodPost, "/v1/auth/apple", "", loginRequest{Token: "t2"})
	var resp2 tokenResponse
	_ = json.Unmarshal(rec2.Body.Bytes(), &resp2)

	listRec := doJSON(t, mux, http.MethodGet, "/v1/commutes", resp2.AccessToken, nil)
	var commutes []Commute
	_ = json.Unmarshal(listRec.Body.Bytes(), &commutes)
	if len(commutes) != 1 || commutes[0].ID != c.ID {
		t.Fatalf("expected second login to see the same user's commute, got %+v", commutes)
	}
}

// ---- refresh ----

func TestRefreshRotatesTokenAndOldOneStopsWorking(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
	})

	loginRec := doJSON(t, mux, http.MethodPost, "/v1/auth/apple", "", loginRequest{Token: "t1"})
	var session tokenResponse
	_ = json.Unmarshal(loginRec.Body.Bytes(), &session)

	refreshRec := doJSON(t, mux, http.MethodPost, "/v1/auth/refresh", "", refreshRequest{RefreshToken: session.RefreshToken})
	if refreshRec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", refreshRec.Code, refreshRec.Body.String())
	}
	var rotated tokenResponse
	_ = json.Unmarshal(refreshRec.Body.Bytes(), &rotated)
	if rotated.RefreshToken == session.RefreshToken {
		t.Fatal("expected refresh to issue a new refresh token, got the same one back")
	}

	// The old refresh token must now be dead - this is what makes it "single
	// use" instead of a long-lived shared secret.
	reuseRec := doJSON(t, mux, http.MethodPost, "/v1/auth/refresh", "", refreshRequest{RefreshToken: session.RefreshToken})
	if reuseRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected reused refresh token to be rejected with 401, got %d", reuseRec.Code)
	}
}

func TestRefreshWithUnknownTokenReturns401(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, nil)

	rec := doJSON(t, mux, http.MethodPost, "/v1/auth/refresh", "", refreshRequest{RefreshToken: "never-issued"})
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", rec.Code)
	}
}

func TestLogoutRevokesRefreshToken(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
	})

	loginRec := doJSON(t, mux, http.MethodPost, "/v1/auth/apple", "", loginRequest{Token: "t1"})
	var session tokenResponse
	_ = json.Unmarshal(loginRec.Body.Bytes(), &session)

	logoutRec := doJSON(t, mux, http.MethodPost, "/v1/auth/logout", "", refreshRequest{RefreshToken: session.RefreshToken})
	if logoutRec.Code != http.StatusNoContent {
		t.Fatalf("expected 204, got %d", logoutRec.Code)
	}

	reuseRec := doJSON(t, mux, http.MethodPost, "/v1/auth/refresh", "", refreshRequest{RefreshToken: session.RefreshToken})
	if reuseRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected refresh token to be dead after logout, got %d", reuseRec.Code)
	}
}

// ---- auth middleware ----

func TestCommuteEndpointsRequireBearerToken(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, nil)

	rec := doJSON(t, mux, http.MethodGet, "/v1/commutes", "", nil)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 with no Authorization header, got %d", rec.Code)
	}
}

func TestCommuteEndpointsRejectGarbageToken(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, nil)

	rec := doJSON(t, mux, http.MethodGet, "/v1/commutes", "not-a-real-token", nil)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 with an invalid token, got %d", rec.Code)
	}
}

// ---- commute CRUD ----

func loggedInSession(t *testing.T, mux *http.ServeMux) tokenResponse {
	t.Helper()
	rec := doJSON(t, mux, http.MethodPost, "/v1/auth/apple", "", loginRequest{Token: "t1"})
	var session tokenResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &session); err != nil {
		t.Fatalf("failed to decode login response: %v", err)
	}
	return session
}

func TestCreateListAndDeleteCommute(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
	})
	session := loggedInSession(t, mux)

	c := validCommute()
	createRec := doJSON(t, mux, http.MethodPost, "/v1/commutes", session.AccessToken, c)
	if createRec.Code != http.StatusCreated {
		t.Fatalf("expected 201, got %d: %s", createRec.Code, createRec.Body.String())
	}

	listRec := doJSON(t, mux, http.MethodGet, "/v1/commutes", session.AccessToken, nil)
	var commutes []Commute
	_ = json.Unmarshal(listRec.Body.Bytes(), &commutes)
	if len(commutes) != 1 {
		t.Fatalf("expected 1 commute, got %d", len(commutes))
	}

	deleteRec := doJSON(t, mux, http.MethodDelete, "/v1/commutes/"+c.ID, session.AccessToken, nil)
	if deleteRec.Code != http.StatusNoContent {
		t.Fatalf("expected 204, got %d", deleteRec.Code)
	}

	listAfterRec := doJSON(t, mux, http.MethodGet, "/v1/commutes", session.AccessToken, nil)
	var afterDelete []Commute
	_ = json.Unmarshal(listAfterRec.Body.Bytes(), &afterDelete)
	if len(afterDelete) != 0 {
		t.Fatalf("expected 0 commutes after delete, got %d", len(afterDelete))
	}
}

func TestCreateCommuteRejectsInvalidUUID(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
	})
	session := loggedInSession(t, mux)

	c := validCommute()
	c.ID = "not-a-uuid"
	rec := doJSON(t, mux, http.MethodPost, "/v1/commutes", session.AccessToken, c)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400, got %d", rec.Code)
	}
}

func TestCreateCommuteRejectsInvalidFields(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
	})
	session := loggedInSession(t, mux)

	c := validCommute()
	c.Name = ""
	rec := doJSON(t, mux, http.MethodPost, "/v1/commutes", session.AccessToken, c)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for empty name, got %d", rec.Code)
	}
}

func TestCreateCommuteIsIdempotentForSameUser(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
	})
	session := loggedInSession(t, mux)

	c := validCommute()
	first := doJSON(t, mux, http.MethodPost, "/v1/commutes", session.AccessToken, c)
	second := doJSON(t, mux, http.MethodPost, "/v1/commutes", session.AccessToken, c)
	if first.Code != http.StatusCreated || second.Code != http.StatusCreated {
		t.Fatalf("expected both retried creates to succeed, got %d and %d", first.Code, second.Code)
	}

	listRec := doJSON(t, mux, http.MethodGet, "/v1/commutes", session.AccessToken, nil)
	var commutes []Commute
	_ = json.Unmarshal(listRec.Body.Bytes(), &commutes)
	if len(commutes) != 1 {
		t.Fatalf("expected retried create to not duplicate the commute, got %d rows", len(commutes))
	}
}

func TestCreateCommuteConflictsWhenIDBelongsToAnotherUser(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple":  &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
		"google": &fakeVerifier{identity: Identity{Subject: "google-sub-2"}},
	})

	appleSession := loggedInSession(t, mux)
	c := validCommute()
	if rec := doJSON(t, mux, http.MethodPost, "/v1/commutes", appleSession.AccessToken, c); rec.Code != http.StatusCreated {
		t.Fatalf("setup: expected 201, got %d", rec.Code)
	}

	googleLoginRec := doJSON(t, mux, http.MethodPost, "/v1/auth/google", "", loginRequest{Token: "g1"})
	var googleSession tokenResponse
	_ = json.Unmarshal(googleLoginRec.Body.Bytes(), &googleSession)

	rec := doJSON(t, mux, http.MethodPost, "/v1/commutes", googleSession.AccessToken, c)
	if rec.Code != http.StatusConflict {
		t.Fatalf("expected 409 when another user's commute id is reused, got %d", rec.Code)
	}
}

func TestUpdateCommuteNotFoundForOtherUsersCommute(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple":  &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
		"google": &fakeVerifier{identity: Identity{Subject: "google-sub-2"}},
	})

	appleSession := loggedInSession(t, mux)
	c := validCommute()
	doJSON(t, mux, http.MethodPost, "/v1/commutes", appleSession.AccessToken, c)

	googleLoginRec := doJSON(t, mux, http.MethodPost, "/v1/auth/google", "", loginRequest{Token: "g1"})
	var googleSession tokenResponse
	_ = json.Unmarshal(googleLoginRec.Body.Bytes(), &googleSession)

	c.Name = "Hijacked"
	rec := doJSON(t, mux, http.MethodPut, "/v1/commutes/"+c.ID, googleSession.AccessToken, c)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 when updating another user's commute, got %d", rec.Code)
	}
}

func TestUpdateCommuteSucceedsForOwner(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple": &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
	})
	session := loggedInSession(t, mux)

	c := validCommute()
	doJSON(t, mux, http.MethodPost, "/v1/commutes", session.AccessToken, c)

	c.Name = "Updated Name"
	rec := doJSON(t, mux, http.MethodPut, "/v1/commutes/"+c.ID, session.AccessToken, c)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var updated Commute
	_ = json.Unmarshal(rec.Body.Bytes(), &updated)
	if updated.Name != "Updated Name" {
		t.Fatalf("expected updated name, got %q", updated.Name)
	}
}

func TestDeleteCommuteNotFoundForOtherUsersCommute(t *testing.T) {
	store := newFakeStore()
	mux := newTestHandler(t, store, map[string]ProviderVerifier{
		"apple":  &fakeVerifier{identity: Identity{Subject: "apple-sub-1"}},
		"google": &fakeVerifier{identity: Identity{Subject: "google-sub-2"}},
	})

	appleSession := loggedInSession(t, mux)
	c := validCommute()
	doJSON(t, mux, http.MethodPost, "/v1/commutes", appleSession.AccessToken, c)

	googleLoginRec := doJSON(t, mux, http.MethodPost, "/v1/auth/google", "", loginRequest{Token: "g1"})
	var googleSession tokenResponse
	_ = json.Unmarshal(googleLoginRec.Body.Bytes(), &googleSession)

	rec := doJSON(t, mux, http.MethodDelete, "/v1/commutes/"+c.ID, googleSession.AccessToken, nil)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 when deleting another user's commute, got %d", rec.Code)
	}
}

// ---- validateCommute ----

func TestValidateCommuteRejectsBadDirectionID(t *testing.T) {
	c := validCommute()
	c.DirectionID = 5
	if err := validateCommute(c); err == nil {
		t.Fatal("expected error for invalid direction_id")
	}
}

func TestValidateCommuteRejectsBadArrivalTime(t *testing.T) {
	c := validCommute()
	c.ArrivalHour = 24
	if err := validateCommute(c); err == nil {
		t.Fatal("expected error for out-of-range arrival_hour")
	}
}

func TestValidateCommuteRejectsEmptyActiveDays(t *testing.T) {
	c := validCommute()
	c.ActiveDays = nil
	if err := validateCommute(c); err == nil {
		t.Fatal("expected error for empty active_days")
	}
}

func TestValidateCommuteAcceptsValidInput(t *testing.T) {
	if err := validateCommute(validCommute()); err != nil {
		t.Fatalf("expected valid commute to pass validation, got: %v", err)
	}
}
