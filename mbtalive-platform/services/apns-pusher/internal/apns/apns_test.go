package apns

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"testing"
)

func TestBuildPayloadShape(t *testing.T) {
	raw, err := BuildPayload(Alert{Title: "Commute alert", Body: "Leave by 8:15 AM."}, "Green-E")
	if err != nil {
		t.Fatalf("BuildPayload: %v", err)
	}
	var p map[string]any
	if err := json.Unmarshal(raw, &p); err != nil {
		t.Fatalf("not JSON: %v", err)
	}
	if p["route_id"] != "Green-E" {
		t.Errorf("route_id = %v", p["route_id"])
	}
	aps, _ := p["aps"].(map[string]any)
	if aps == nil || aps["sound"] != "default" {
		t.Fatalf("aps = %v", p["aps"])
	}
	alert, _ := aps["alert"].(map[string]any)
	if alert["title"] != "Commute alert" || alert["body"] != "Leave by 8:15 AM." {
		t.Errorf("alert = %v", alert)
	}
	if _, present := alert["subtitle"]; present {
		t.Error("subtitle should be omitted when empty")
	}
}

func TestBuildPayloadIncludesSubtitle(t *testing.T) {
	raw, _ := BuildPayload(Alert{Title: "t", Subtitle: "Green Line E", Body: "b"}, "Green-E")
	var p map[string]any
	_ = json.Unmarshal(raw, &p)
	alert := p["aps"].(map[string]any)["alert"].(map[string]any)
	if alert["subtitle"] != "Green Line E" {
		t.Errorf("subtitle = %v", alert["subtitle"])
	}
}

func TestNewWithoutKeyIsDryRun(t *testing.T) {
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	c, err := New(Config{}, logger) // no KeyPath
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if !c.DryRun() {
		t.Error("expected dry-run when no key configured")
	}
	// A dry-run push must succeed without touching the network.
	if err := c.PushAlert(context.Background(), "devtoken", "u1", "Green-E", Alert{Title: "t", Body: "b"}); err != nil {
		t.Errorf("dry-run PushAlert returned error: %v", err)
	}
}

func TestNewWithMalformedKeyErrors(t *testing.T) {
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	// Point at a path that isn't a valid .p8 (this test file itself).
	if _, err := New(Config{KeyPath: "apns_test.go"}, logger); err == nil {
		t.Error("expected error for malformed key")
	}
}
