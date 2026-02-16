package schedule

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"time"

	"go.opentelemetry.io/otel/attribute"
	otelmetric "go.opentelemetry.io/otel/metric"
)

// key is the Redis hash field (and, before the Redis migration, the
// in-memory map key) identifying one scheduled arrival.
func key(tripID, stopID string) string {
	return tripID + "|" + stopID
}

type scheduleResponse struct {
	Data []struct {
		Attributes struct {
			ArrivalTime *string `json:"arrival_time"`
		} `json:"attributes"`
		Relationships struct {
			Trip struct {
				Data struct {
					ID string `json:"id"`
				} `json:"data"`
			} `json:"trip"`
			Stop struct {
				Data struct {
					ID string `json:"id"`
				} `json:"data"`
			} `json:"stop"`
		} `json:"relationships"`
	} `json:"data"`
}

// fetchRouteSchedule is unchanged by the Redis migration - only the storage
// layer (this file's caller, in cache.go) changed. This is still the only
// thing that actually calls MBTA, and it's now called by at most one
// replica per refresh cycle instead of every replica, thanks to the
// distributed lock in Refresh().
func (c *Cache) fetchRouteSchedule(ctx context.Context, routeID, date string) (map[string]time.Time, error) {
	q := url.Values{
		"filter[route]": {routeID},
		"filter[date]":  {date},
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.baseURL+"/schedules?"+q.Encode(), nil)
	if err != nil {
		return nil, err
	}
	if c.apiKey != "" {
		req.Header.Set("X-API-Key", c.apiKey)
	}

	resp, err := c.httpClient.Do(req)
	if err != nil {
		c.requestCount.Add(ctx, 1, otelmetric.WithAttributes(
			attribute.String("endpoint", "schedules"), attribute.String("outcome", "error"),
		))
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		c.requestCount.Add(ctx, 1, otelmetric.WithAttributes(
			attribute.String("endpoint", "schedules"), attribute.String("outcome", "error"),
		))
		return nil, fmt.Errorf("unexpected status %d: %s", resp.StatusCode, body)
	}
	c.requestCount.Add(ctx, 1, otelmetric.WithAttributes(
		attribute.String("endpoint", "schedules"), attribute.String("outcome", "success"),
	))

	var parsed scheduleResponse
	if err := json.NewDecoder(resp.Body).Decode(&parsed); err != nil {
		return nil, err
	}

	entries := make(map[string]time.Time, len(parsed.Data))
	for _, d := range parsed.Data {
		if d.Attributes.ArrivalTime == nil {
			continue
		}
		t, err := time.Parse(time.RFC3339, *d.Attributes.ArrivalTime)
		if err != nil {
			continue
		}
		entries[key(d.Relationships.Trip.Data.ID, d.Relationships.Stop.Data.ID)] = t
	}
	return entries, nil
}
