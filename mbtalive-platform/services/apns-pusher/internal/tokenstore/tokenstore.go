// Package tokenstore is the in-memory materialized view of the
// mbta-device-tokens compacted topic: which push tokens belong to which user.
// The hydrator thread writes; the notification consumer reads. A user may have
// several devices, so lookups return all tokens for a user.
package tokenstore

import "sync"

type Entry struct {
	UserID      string
	DeviceToken string
	BundleID    string
	Environment string
}

type Store struct {
	mu      sync.RWMutex
	byToken map[string]Entry               // device token -> entry
	byUser  map[string]map[string]struct{} // user id -> set of device tokens
}

func New() *Store {
	return &Store{
		byToken: make(map[string]Entry),
		byUser:  make(map[string]map[string]struct{}),
	}
}

func (s *Store) Upsert(e Entry) {
	s.mu.Lock()
	defer s.mu.Unlock()

	// If this token was previously mapped to a different user, detach it from
	// the old user's set first so a re-registration under a new account can't
	// leave a stale cross-user mapping.
	if prev, ok := s.byToken[e.DeviceToken]; ok && prev.UserID != e.UserID {
		s.removeFromUser(prev.UserID, e.DeviceToken)
	}

	s.byToken[e.DeviceToken] = e
	if s.byUser[e.UserID] == nil {
		s.byUser[e.UserID] = make(map[string]struct{})
	}
	s.byUser[e.UserID][e.DeviceToken] = struct{}{}
}

func (s *Store) Delete(token string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if prev, ok := s.byToken[token]; ok {
		s.removeFromUser(prev.UserID, token)
		delete(s.byToken, token)
	}
}

// TokensFor returns all registered device entries for a user (empty if none).
func (s *Store) TokensFor(userID string) []Entry {
	s.mu.RLock()
	defer s.mu.RUnlock()
	tokens := s.byUser[userID]
	out := make([]Entry, 0, len(tokens))
	for t := range tokens {
		if e, ok := s.byToken[t]; ok {
			out = append(out, e)
		}
	}
	return out
}

func (s *Store) Len() int {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return len(s.byToken)
}

// removeFromUser drops one token from a user's set, cleaning up the set if it
// becomes empty. Caller holds the write lock.
func (s *Store) removeFromUser(userID, token string) {
	set := s.byUser[userID]
	if set == nil {
		return
	}
	delete(set, token)
	if len(set) == 0 {
		delete(s.byUser, userID)
	}
}
