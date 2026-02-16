package mbta

import (
	"io"
	"log/slog"
	"testing"
)

func newTestStream(onEvent func(StreamEvent)) *Stream {
	return &Stream{
		Name:    "test",
		Logger:  slog.New(slog.NewTextHandler(io.Discard, nil)),
		OnEvent: onEvent,
	}
}

func TestDispatchReset(t *testing.T) {
	var got StreamEvent
	s := newTestStream(func(e StreamEvent) { got = e })

	data := `[{"id":"1","type":"prediction","attributes":{},"relationships":{"route":{"data":{"id":"Red","type":"route"}}}}]`
	s.dispatch(EventReset, data)

	if got.Type != EventReset {
		t.Fatalf("expected reset event, got %s", got.Type)
	}
	if len(got.Resources) != 1 {
		t.Fatalf("expected 1 resource, got %d", len(got.Resources))
	}
	if got.Resources[0].RouteID() != "Red" {
		t.Fatalf("expected route Red, got %q", got.Resources[0].RouteID())
	}
}

func TestDispatchAddUpdate(t *testing.T) {
	for _, evtType := range []EventType{EventAdd, EventUpdate} {
		var got StreamEvent
		s := newTestStream(func(e StreamEvent) { got = e })

		data := `{"id":"42","type":"vehicle","attributes":{},"relationships":{}}`
		s.dispatch(evtType, data)

		if got.Type != evtType {
			t.Fatalf("expected %s event, got %s", evtType, got.Type)
		}
		if len(got.Resources) != 1 || got.Resources[0].ID != "42" {
			t.Fatalf("expected single resource with id 42, got %+v", got.Resources)
		}
	}
}

func TestDispatchRemove(t *testing.T) {
	var got StreamEvent
	s := newTestStream(func(e StreamEvent) { got = e })

	data := `{"id":"99","type":"prediction"}`
	s.dispatch(EventRemove, data)

	if got.Type != EventRemove {
		t.Fatalf("expected remove event, got %s", got.Type)
	}
	if len(got.Removed) != 1 || got.Removed[0].ID != "99" {
		t.Fatalf("expected single removed ref with id 99, got %+v", got.Removed)
	}
}

func TestDispatchMalformedJSONDoesNotPanic(t *testing.T) {
	called := false
	s := newTestStream(func(e StreamEvent) { called = true })

	s.dispatch(EventAdd, `{not valid json`)

	if called {
		t.Fatal("OnEvent should not fire for malformed payloads")
	}
}
