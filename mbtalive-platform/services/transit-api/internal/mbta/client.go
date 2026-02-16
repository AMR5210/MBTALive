// Package mbta is the ONLY place in the platform's read path that talks to
// MBTA's v3 API. It appends the API key server-side and translates MBTA's
// JSON:API response shape into transit-api's own /v1 models. That translation
// is the point: the mobile app depends on OUR contract, so an upstream MBTA
// schema change is a fix here - not an App Store release.
package mbta

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// Arrival is transit-api's own arrival shape (used for both live predictions
// and scheduled arrivals - RealTime distinguishes them). Times are RFC3339
// strings passed through as-is so the client formats them locally.
type Arrival struct {
	ID            string `json:"id"`
	RouteID       string `json:"route_id"`
	TripID        string `json:"trip_id"`
	StopID        string `json:"stop_id"`
	DirectionID   int    `json:"direction_id"`
	Destination   string `json:"destination"`
	ArrivalTime   string `json:"arrival_time,omitempty"`
	DepartureTime string `json:"departure_time,omitempty"`
	Status        string `json:"status,omitempty"`
	RealTime      bool   `json:"real_time"`
}

// Route is transit-api's own subway-route shape.
type Route struct {
	ID        string `json:"id"`
	LongName  string `json:"long_name"`
	ShortName string `json:"short_name"`
	Type      int    `json:"type"`
}

// Stop is transit-api's own stop shape.
type Stop struct {
	ID        string   `json:"id"`
	Name      string   `json:"name"`
	Latitude  *float64 `json:"latitude,omitempty"`
	Longitude *float64 `json:"longitude,omitempty"`
}

// Alert is transit-api's own service-alert shape.
type Alert struct {
	ID          string   `json:"id"`
	Header      string   `json:"header"`
	Description string   `json:"description,omitempty"`
	Effect      string   `json:"effect"`
	Severity    int      `json:"severity"`
	RouteIDs    []string `json:"route_ids"`
	StopIDs     []string `json:"stop_ids"`
}

type Client struct {
	http    *http.Client
	baseURL string
	apiKey  string
}

// New builds a client whose per-request timeout bounds the read API's tail
// latency - a slow MBTA response can't stall a /v1 call longer than `timeout`.
func New(baseURL, apiKey string, timeout time.Duration) *Client {
	return &Client{
		http:    &http.Client{Timeout: timeout},
		baseURL: strings.TrimRight(baseURL, "/"),
		apiKey:  apiKey,
	}
}

// StreamURL builds the upstream MBTA SSE URL (key included) for the relay in
// package transit. Kept here so key handling stays in one place.
func (c *Client) StreamURL(stopID, routeID string) string {
	q := url.Values{}
	q.Set("filter[stop]", stopID)
	q.Set("include", "trip")
	if routeID != "" {
		q.Set("filter[route]", routeID)
	}
	if c.apiKey != "" {
		q.Set("api_key", c.apiKey)
	}
	return c.baseURL + "/predictions?" + q.Encode()
}

func (c *Client) get(ctx context.Context, path string, query url.Values) ([]byte, error) {
	if c.apiKey != "" {
		query.Set("api_key", c.apiKey)
	}
	full := c.baseURL + path + "?" + query.Encode()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, full, nil)
	if err != nil {
		return nil, err
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, fmt.Errorf("mbta request: %w", err)
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("mbta read body: %w", err)
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("mbta status %d", resp.StatusCode)
	}
	return body, nil
}

// --- MBTA JSON:API wire shapes (internal to this package) ---

type ref struct {
	Data *struct {
		ID string `json:"id"`
	} `json:"data"`
}

// directionLabel is the last-resort destination when a trip has no headsign.
func directionLabel(directionID int) string {
	if directionID == 0 {
		return "Outbound"
	}
	return "Inbound"
}

type arrivalsDoc struct {
	Data []struct {
		ID         string `json:"id"`
		Attributes struct {
			ArrivalTime   string `json:"arrival_time"`
			DepartureTime string `json:"departure_time"`
			DirectionID   *int   `json:"direction_id"`
			Status        string `json:"status"`
		} `json:"attributes"`
		Relationships struct {
			Route ref `json:"route"`
			Stop  ref `json:"stop"`
			Trip  ref `json:"trip"`
		} `json:"relationships"`
	} `json:"data"`
	Included []struct {
		Type       string `json:"type"`
		ID         string `json:"id"`
		Attributes struct {
			Headsign string `json:"headsign"`
		} `json:"attributes"`
	} `json:"included"`
}

// mapArrivals is shared by Predictions and Schedules - same JSON:API shape.
func mapArrivals(body []byte, realTime bool) ([]Arrival, error) {
	var doc arrivalsDoc
	if err := json.Unmarshal(body, &doc); err != nil {
		return nil, fmt.Errorf("decode arrivals: %w", err)
	}

	headsigns := make(map[string]string)
	for _, inc := range doc.Included {
		if inc.Type == "trip" {
			headsigns[inc.ID] = inc.Attributes.Headsign
		}
	}

	out := make([]Arrival, 0, len(doc.Data))
	for _, d := range doc.Data {
		if d.Attributes.ArrivalTime == "" && d.Attributes.DepartureTime == "" {
			continue // not actionable
		}
		a := Arrival{
			ID:            d.ID,
			ArrivalTime:   d.Attributes.ArrivalTime,
			DepartureTime: d.Attributes.DepartureTime,
			Status:        d.Attributes.Status,
			RealTime:      realTime,
		}
		if d.Attributes.DirectionID != nil {
			a.DirectionID = *d.Attributes.DirectionID
		}
		if d.Relationships.Route.Data != nil {
			a.RouteID = d.Relationships.Route.Data.ID
		}
		if d.Relationships.Stop.Data != nil {
			a.StopID = d.Relationships.Stop.Data.ID
		}
		if d.Relationships.Trip.Data != nil {
			a.TripID = d.Relationships.Trip.Data.ID
			a.Destination = headsigns[a.TripID]
		}
		if a.Destination == "" {
			a.Destination = directionLabel(a.DirectionID) // tier-2 fallback, server-side
		}
		out = append(out, a)
	}
	return out, nil
}

// Predictions returns upcoming real-time arrivals for a stop.
func (c *Client) Predictions(ctx context.Context, stopID, routeID string) ([]Arrival, error) {
	q := url.Values{}
	q.Set("filter[stop]", stopID)
	q.Set("include", "trip")
	q.Set("fields[prediction]", "arrival_time,departure_time,direction_id,status")
	q.Set("fields[trip]", "headsign")
	if routeID != "" {
		q.Set("filter[route]", routeID)
	}
	body, err := c.get(ctx, "/predictions", q)
	if err != nil {
		return nil, err
	}
	return mapArrivals(body, true)
}

// Schedules returns the published timetable for a stop (RealTime=false).
func (c *Client) Schedules(ctx context.Context, stopID, routeID string) ([]Arrival, error) {
	q := url.Values{}
	q.Set("filter[stop]", stopID)
	q.Set("include", "trip")
	q.Set("fields[schedule]", "arrival_time,departure_time,direction_id")
	q.Set("fields[trip]", "headsign")
	q.Set("sort", "arrival_time")
	if routeID != "" {
		q.Set("filter[route]", routeID)
	}
	body, err := c.get(ctx, "/schedules", q)
	if err != nil {
		return nil, err
	}
	return mapArrivals(body, false)
}

type routesDoc struct {
	Data []struct {
		ID         string `json:"id"`
		Attributes struct {
			LongName  string `json:"long_name"`
			ShortName string `json:"short_name"`
			Type      int    `json:"type"`
		} `json:"attributes"`
	} `json:"data"`
}

// Routes returns the subway routes (light + heavy rail: types 0 and 1).
func (c *Client) Routes(ctx context.Context) ([]Route, error) {
	q := url.Values{}
	q.Set("filter[type]", "0,1")
	q.Set("fields[route]", "long_name,short_name,type")

	body, err := c.get(ctx, "/routes", q)
	if err != nil {
		return nil, err
	}
	var doc routesDoc
	if err := json.Unmarshal(body, &doc); err != nil {
		return nil, fmt.Errorf("decode routes: %w", err)
	}
	out := make([]Route, 0, len(doc.Data))
	for _, d := range doc.Data {
		out = append(out, Route{
			ID:        d.ID,
			LongName:  d.Attributes.LongName,
			ShortName: d.Attributes.ShortName,
			Type:      d.Attributes.Type,
		})
	}
	return out, nil
}

type stopsDoc struct {
	Data []struct {
		ID         string `json:"id"`
		Attributes struct {
			Name      string   `json:"name"`
			Latitude  *float64 `json:"latitude"`
			Longitude *float64 `json:"longitude"`
		} `json:"attributes"`
	} `json:"data"`
}

func (c *Client) mapStops(body []byte) ([]Stop, error) {
	var doc stopsDoc
	if err := json.Unmarshal(body, &doc); err != nil {
		return nil, fmt.Errorf("decode stops: %w", err)
	}
	out := make([]Stop, 0, len(doc.Data))
	for _, d := range doc.Data {
		out = append(out, Stop{
			ID:        d.ID,
			Name:      d.Attributes.Name,
			Latitude:  d.Attributes.Latitude,
			Longitude: d.Attributes.Longitude,
		})
	}
	return out, nil
}

// Stops returns the stops served by a route, in route order.
func (c *Client) Stops(ctx context.Context, routeID string) ([]Stop, error) {
	q := url.Values{}
	q.Set("filter[route]", routeID)
	q.Set("fields[stop]", "name,latitude,longitude")
	body, err := c.get(ctx, "/stops", q)
	if err != nil {
		return nil, err
	}
	return c.mapStops(body)
}

type stopParentsDoc struct {
	Data []struct {
		ID            string `json:"id"`
		Relationships struct {
			ParentStation struct {
				Data *struct {
					ID string `json:"id"`
				} `json:"data"`
			} `json:"parent_station"`
		} `json:"relationships"`
	} `json:"data"`
}

// StopParents returns a childStopID -> parentStationID map for all subway
// stops. The hot cache uses it to index predictions (which carry child
// platform stops like "70239") under their parent station ("place-nuniv"),
// which is what the app actually queries.
func (c *Client) StopParents(ctx context.Context) (map[string]string, error) {
	q := url.Values{}
	q.Set("filter[route_type]", "0,1")
	q.Set("include", "parent_station")
	q.Set("fields[stop]", "name")
	body, err := c.get(ctx, "/stops", q)
	if err != nil {
		return nil, err
	}
	var doc stopParentsDoc
	if err := json.Unmarshal(body, &doc); err != nil {
		return nil, fmt.Errorf("decode stop parents: %w", err)
	}
	out := make(map[string]string, len(doc.Data))
	for _, d := range doc.Data {
		if d.Relationships.ParentStation.Data != nil {
			out[d.ID] = d.Relationships.ParentStation.Data.ID
		}
	}
	return out, nil
}

// AllStops returns every subway stop (for nearest-stop / search).
func (c *Client) AllStops(ctx context.Context) ([]Stop, error) {
	q := url.Values{}
	q.Set("filter[route_type]", "0,1")
	q.Set("page[limit]", "500")
	q.Set("fields[stop]", "name,latitude,longitude")
	body, err := c.get(ctx, "/stops", q)
	if err != nil {
		return nil, err
	}
	return c.mapStops(body)
}

type routeDirectionsDoc struct {
	Data struct {
		Attributes struct {
			DirectionDestinations []string `json:"direction_destinations"`
		} `json:"attributes"`
	} `json:"data"`
}

// RouteDirections returns a route's [direction0, direction1] terminal names -
// the destination fallback the app's live-stream parser uses when a trip has
// no headsign.
func (c *Client) RouteDirections(ctx context.Context, routeID string) ([]string, error) {
	q := url.Values{}
	q.Set("fields[route]", "direction_destinations")

	body, err := c.get(ctx, "/routes/"+url.PathEscape(routeID), q)
	if err != nil {
		return nil, err
	}
	var doc routeDirectionsDoc
	if err := json.Unmarshal(body, &doc); err != nil {
		return nil, fmt.Errorf("decode route directions: %w", err)
	}
	return doc.Data.Attributes.DirectionDestinations, nil
}

// --- SSE stream reshaping (reset/add/update payloads -> owned Arrivals) ---
//
// MBTA's SSE reset payload is a bare JSON array of mixed JSON:API resources
// (predictions + trips); add/update are a single resource. MBTA frequently
// leaves a prediction's own `trip_headsign` null - the reliable destination is
// the `headsign` on the included `trip` resource (we request include=trip). So
// reshaping is stateful per connection: a StreamMapper records trip.id ->
// headsign as trip frames arrive and upgrades each prediction's destination
// from that map (falling back to the prediction's trip_headsign, then the
// direction label).

type streamResource struct {
	ID         string `json:"id"`
	Type       string `json:"type"`
	Attributes struct {
		ArrivalTime   string `json:"arrival_time"`
		DepartureTime string `json:"departure_time"`
		DirectionID   *int   `json:"direction_id"`
		Status        string `json:"status"`
		TripHeadsign  string `json:"trip_headsign"` // prediction attr (often null)
		Headsign      string `json:"headsign"`      // trip attr (the reliable one)
	} `json:"attributes"`
	Relationships struct {
		Route ref `json:"route"`
		Stop  ref `json:"stop"`
		Trip  ref `json:"trip"`
	} `json:"relationships"`
}

func (r streamResource) toArrival() (Arrival, bool) {
	if r.Type != "prediction" {
		return Arrival{}, false // trip resources carry no arrival of their own
	}
	if r.Attributes.ArrivalTime == "" && r.Attributes.DepartureTime == "" {
		return Arrival{}, false
	}
	a := Arrival{
		ID:            r.ID,
		ArrivalTime:   r.Attributes.ArrivalTime,
		DepartureTime: r.Attributes.DepartureTime,
		Status:        r.Attributes.Status,
		Destination:   r.Attributes.TripHeadsign,
		RealTime:      true,
	}
	if r.Attributes.DirectionID != nil {
		a.DirectionID = *r.Attributes.DirectionID
	}
	if r.Relationships.Route.Data != nil {
		a.RouteID = r.Relationships.Route.Data.ID
	}
	if r.Relationships.Stop.Data != nil {
		a.StopID = r.Relationships.Stop.Data.ID
	}
	if r.Relationships.Trip.Data != nil {
		a.TripID = r.Relationships.Trip.Data.ID
	}
	if a.Destination == "" {
		a.Destination = directionLabel(a.DirectionID)
	}
	return a, true
}

// StreamMapper reshapes one MBTA prediction SSE connection into owned Arrivals,
// remembering trip headsigns across frames so a prediction whose own
// trip_headsign is null still resolves to a real destination. Not safe for
// concurrent use: one mapper per connection (or per single-threaded consumer).
type StreamMapper struct {
	tripHeadsigns map[string]string // trip id -> headsign
}

func NewStreamMapper() *StreamMapper {
	return &StreamMapper{tripHeadsigns: make(map[string]string)}
}

func (m *StreamMapper) recordTrip(r streamResource) {
	if r.Type == "trip" && r.ID != "" && r.Attributes.Headsign != "" {
		m.tripHeadsigns[r.ID] = r.Attributes.Headsign
	}
}

// upgrade replaces the destination with the trip's real headsign when known.
func (m *StreamMapper) upgrade(a *Arrival) {
	if h := m.tripHeadsigns[a.TripID]; h != "" {
		a.Destination = h
	}
}

// Reset parses an SSE `reset` payload (array of resources) into owned Arrivals,
// keeping predictions only. Trips are recorded first so ordering never matters.
func (m *StreamMapper) Reset(data []byte) ([]Arrival, error) {
	var resources []streamResource
	if err := json.Unmarshal(data, &resources); err != nil {
		return nil, err
	}
	for _, r := range resources {
		m.recordTrip(r)
	}
	out := make([]Arrival, 0, len(resources))
	for _, r := range resources {
		if a, ok := r.toArrival(); ok {
			m.upgrade(&a)
			out = append(out, a)
		}
	}
	return out, nil
}

// Resource parses an `add`/`update` payload (single resource). A trip resource
// updates the headsign map and returns ok=false (no arrival of its own); a
// prediction returns the owned Arrival with its destination resolved.
func (m *StreamMapper) Resource(data []byte) (Arrival, bool, error) {
	var r streamResource
	if err := json.Unmarshal(data, &r); err != nil {
		return Arrival{}, false, err
	}
	m.recordTrip(r)
	a, ok := r.toArrival()
	if !ok {
		return Arrival{}, false, nil
	}
	m.upgrade(&a)
	return a, true, nil
}

type alertsDoc struct {
	Data []struct {
		ID         string `json:"id"`
		Attributes struct {
			Header         string `json:"header"`
			Description    string `json:"description"`
			Effect         string `json:"effect"`
			Severity       int    `json:"severity"`
			InformedEntity []struct {
				Stop  string `json:"stop"`
				Route string `json:"route"`
			} `json:"informed_entity"`
		} `json:"attributes"`
	} `json:"data"`
}

// Alerts returns active service alerts for a stop (and, when provided, a route
// serving it, for line-wide coverage).
func (c *Client) Alerts(ctx context.Context, stopID, routeID string) ([]Alert, error) {
	q := url.Values{}
	q.Set("filter[stop]", stopID)
	q.Set("filter[activity]", "BOARD,EXIT,RIDE")
	q.Set("filter[datetime]", "NOW")
	q.Set("fields[alert]", "header,description,effect,severity,informed_entity")
	if routeID != "" {
		q.Set("filter[route]", routeID)
	}

	body, err := c.get(ctx, "/alerts", q)
	if err != nil {
		return nil, err
	}
	var doc alertsDoc
	if err := json.Unmarshal(body, &doc); err != nil {
		return nil, fmt.Errorf("decode alerts: %w", err)
	}

	out := make([]Alert, 0, len(doc.Data))
	for _, d := range doc.Data {
		routeSet := map[string]struct{}{}
		stopSet := map[string]struct{}{}
		routeIDs := []string{}
		stopIDs := []string{}
		for _, ie := range d.Attributes.InformedEntity {
			if ie.Route != "" {
				if _, ok := routeSet[ie.Route]; !ok {
					routeSet[ie.Route] = struct{}{}
					routeIDs = append(routeIDs, ie.Route)
				}
			}
			if ie.Stop != "" {
				if _, ok := stopSet[ie.Stop]; !ok {
					stopSet[ie.Stop] = struct{}{}
					stopIDs = append(stopIDs, ie.Stop)
				}
			}
		}
		out = append(out, Alert{
			ID:          d.ID,
			Header:      d.Attributes.Header,
			Description: d.Attributes.Description,
			Effect:      d.Attributes.Effect,
			Severity:    d.Attributes.Severity,
			RouteIDs:    routeIDs,
			StopIDs:     stopIDs,
		})
	}
	return out, nil
}
