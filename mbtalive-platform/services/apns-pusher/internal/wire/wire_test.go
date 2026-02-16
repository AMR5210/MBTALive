package wire

import "testing"

func TestParseNotification(t *testing.T) {
	n, ok := ParseNotification([]byte(`{"user_id":"u1","route_id":"Green-E","kind":"commute_impact","text":"Leave by 8:15."}`))
	if !ok {
		t.Fatal("expected ok")
	}
	if n.UserID != "u1" || n.RouteID != "Green-E" || n.Kind != "commute_impact" || n.Text == "" {
		t.Errorf("unexpected parse: %+v", n)
	}
}

func TestParseNotificationSkipsSystemWide(t *testing.T) {
	// llm-gateway summaries have no user_id - this bridge must skip them.
	if _, ok := ParseNotification([]byte(`{"route_id":"Green-E","kind":"alert_summary","text":"Delays."}`)); ok {
		t.Error("expected system-wide notification to be skipped")
	}
}

func TestParseNotificationMalformed(t *testing.T) {
	if _, ok := ParseNotification([]byte("not json")); ok {
		t.Error("expected malformed to be skipped")
	}
}

func TestParseDeviceTokenRegister(t *testing.T) {
	token, entry, ok := ParseDeviceToken([]byte("abc123"), []byte(`{"user_id":"u1","device_token":"abc123","environment":"sandbox"}`))
	if !ok || entry == nil {
		t.Fatalf("expected register, got ok=%v entry=%v", ok, entry)
	}
	if token != "abc123" || entry.UserID != "u1" {
		t.Errorf("unexpected: token=%s entry=%+v", token, entry)
	}
}

func TestParseDeviceTokenTombstone(t *testing.T) {
	token, entry, ok := ParseDeviceToken([]byte("abc123"), nil)
	if !ok || entry != nil || token != "abc123" {
		t.Errorf("expected tombstone delete, got ok=%v entry=%v token=%s", ok, entry, token)
	}
}

func TestParseDeviceTokenBadInput(t *testing.T) {
	if _, _, ok := ParseDeviceToken(nil, []byte("{}")); ok {
		t.Error("expected missing key to be skipped")
	}
	if _, _, ok := ParseDeviceToken([]byte("k"), []byte("not json")); ok {
		t.Error("expected malformed value to be skipped")
	}
}
