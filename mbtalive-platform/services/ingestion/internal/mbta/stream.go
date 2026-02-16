package mbta

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/url"
	"strings"
	"time"
)

type EventType string

const (
	EventReset  EventType = "reset"
	EventAdd    EventType = "add"
	EventUpdate EventType = "update"
	EventRemove EventType = "remove"
)

// StreamEvent normalizes MBTA's SSE frames: reset/add/update carry full
// resources, remove carries only id/type references.
type StreamEvent struct {
	Type      EventType
	Resources []Resource
	Removed   []RemoveRef
}

// Stream holds one long-lived SSE connection to an MBTA endpoint covering
// every subway route at once (via filter[route_type]=0,1), rather than one
// connection per route or per stop - the difference from the iOS app's
// MBTAStreamingService, which only streams the currently viewed stop.
type Stream struct {
	Name       string // "predictions", "vehicles", "alerts" - used in logs/metrics
	BaseURL    string
	APIKey     string
	Path       string
	Query      url.Values
	HTTPClient *http.Client
	Logger     *slog.Logger
	OnEvent    func(StreamEvent)
	OnState    func(connected bool)
}

const (
	initialBackoff = 2 * time.Second
	maxBackoff     = 60 * time.Second
)

// Run blocks until ctx is cancelled, reconnecting with exponential backoff
// (capped at 60s) on any disconnect - the same pattern MBTAStreamingService.swift
// uses client-side, applied here server-side across the whole route set.
func (s *Stream) Run(ctx context.Context) {
	backoff := initialBackoff
	for ctx.Err() == nil {
		connected, err := s.connect(ctx)
		if s.OnState != nil {
			s.OnState(false)
		}
		if err != nil {
			s.Logger.Error("stream disconnected", "stream", s.Name, "err", err)
		}
		if ctx.Err() != nil {
			return
		}
		if connected {
			backoff = initialBackoff // a connection that was actually established resets backoff
			continue
		}
		s.Logger.Warn("reconnecting", "stream", s.Name, "backoff", backoff)
		select {
		case <-ctx.Done():
			return
		case <-time.After(backoff):
		}
		backoff *= 2
		if backoff > maxBackoff {
			backoff = maxBackoff
		}
	}
}

func (s *Stream) connect(ctx context.Context) (connected bool, err error) {
	u := fmt.Sprintf("%s%s?%s", s.BaseURL, s.Path, s.Query.Encode())
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return false, err
	}
	req.Header.Set("Accept", "text/event-stream")
	if s.APIKey != "" {
		req.Header.Set("X-API-Key", s.APIKey)
	}

	resp, err := s.HTTPClient.Do(req)
	if err != nil {
		return false, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return false, fmt.Errorf("unexpected status %d from %s", resp.StatusCode, s.Path)
	}

	if s.OnState != nil {
		s.OnState(true)
	}
	s.Logger.Info("stream connected", "stream", s.Name)

	scanner := bufio.NewScanner(resp.Body)
	scanner.Buffer(make([]byte, 0, 64*1024), 1024*1024) // resets can be large payloads

	var eventType string
	var dataLines []string

	flush := func() {
		if eventType == "" || len(dataLines) == 0 {
			return
		}
		s.dispatch(EventType(eventType), strings.Join(dataLines, "\n"))
		eventType = ""
		dataLines = nil
	}

	for scanner.Scan() {
		if ctx.Err() != nil {
			return true, ctx.Err()
		}
		line := scanner.Text()
		switch {
		case line == "":
			flush()
		case strings.HasPrefix(line, "event:"):
			eventType = strings.TrimSpace(strings.TrimPrefix(line, "event:"))
		case strings.HasPrefix(line, "data:"):
			dataLines = append(dataLines, strings.TrimSpace(strings.TrimPrefix(line, "data:")))
		}
	}
	flush()
	if err := scanner.Err(); err != nil {
		return true, err
	}
	return true, fmt.Errorf("stream closed by server")
}

func (s *Stream) dispatch(eventType EventType, data string) {
	switch eventType {
	case EventReset:
		var resources []Resource
		if err := json.Unmarshal([]byte(data), &resources); err != nil {
			s.Logger.Error("failed to decode reset event", "stream", s.Name, "err", err)
			return
		}
		s.OnEvent(StreamEvent{Type: EventReset, Resources: resources})
	case EventAdd, EventUpdate:
		var resource Resource
		if err := json.Unmarshal([]byte(data), &resource); err != nil {
			s.Logger.Error("failed to decode event", "stream", s.Name, "event", eventType, "err", err)
			return
		}
		s.OnEvent(StreamEvent{Type: eventType, Resources: []Resource{resource}})
	case EventRemove:
		var ref RemoveRef
		if err := json.Unmarshal([]byte(data), &ref); err != nil {
			s.Logger.Error("failed to decode remove event", "stream", s.Name, "err", err)
			return
		}
		s.OnEvent(StreamEvent{Type: EventRemove, Removed: []RemoveRef{ref}})
	default:
		// MBTA also sends a keep-alive comment/event some client libraries
		// surface as an empty/unknown event - safe to ignore.
	}
}
