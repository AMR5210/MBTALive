package tokenstore

import "testing"

func TestUpsertAndLookup(t *testing.T) {
	s := New()
	s.Upsert(Entry{UserID: "u1", DeviceToken: "t1"})
	s.Upsert(Entry{UserID: "u1", DeviceToken: "t2"})
	s.Upsert(Entry{UserID: "u2", DeviceToken: "t3"})

	if got := len(s.TokensFor("u1")); got != 2 {
		t.Errorf("u1 tokens = %d, want 2", got)
	}
	if got := len(s.TokensFor("u2")); got != 1 {
		t.Errorf("u2 tokens = %d, want 1", got)
	}
	if got := len(s.TokensFor("nobody")); got != 0 {
		t.Errorf("unknown user tokens = %d, want 0", got)
	}
}

func TestDelete(t *testing.T) {
	s := New()
	s.Upsert(Entry{UserID: "u1", DeviceToken: "t1"})
	s.Delete("t1")
	if got := len(s.TokensFor("u1")); got != 0 {
		t.Errorf("after delete u1 tokens = %d, want 0", got)
	}
	if s.Len() != 0 {
		t.Errorf("store len = %d, want 0", s.Len())
	}
}

func TestTokenReassignedToNewUser(t *testing.T) {
	s := New()
	s.Upsert(Entry{UserID: "u1", DeviceToken: "shared"})
	// Same device now belongs to u2 (e.g. account switch on the device).
	s.Upsert(Entry{UserID: "u2", DeviceToken: "shared"})

	if got := len(s.TokensFor("u1")); got != 0 {
		t.Errorf("u1 should no longer own the token, got %d", got)
	}
	if got := len(s.TokensFor("u2")); got != 1 {
		t.Errorf("u2 should own the token, got %d", got)
	}
}
