// Package wire holds the JSON contracts this service reads off Kafka.
// Duplicated rather than shared (a small contract, not shared internals) -
// same convention as the other services.
package wire

import "encoding/json"

// Notification is what commute-notifier (and llm-gateway) publish to
// mbta-notifications. Only the fields this bridge needs.
type Notification struct {
	UserID  string `json:"user_id"`
	RouteID string `json:"route_id"`
	Kind    string `json:"kind"`
	Text    string `json:"text"`
}

// ParseNotification returns the notification, or ok=false if it isn't one this
// bridge should deliver. llm-gateway's system-wide summaries carry no user_id,
// so they're skipped here - this bridge only delivers per-user notifications.
func ParseNotification(b []byte) (Notification, bool) {
	var n Notification
	if err := json.Unmarshal(b, &n); err != nil {
		return Notification{}, false
	}
	if n.UserID == "" || n.Text == "" {
		return Notification{}, false
	}
	return n, true
}

// DeviceToken is the mbta-device-tokens compacted changelog value. The Kafka
// message is keyed by the device token; a nil value is a tombstone (the device
// unregistered / the token rotated away).
type DeviceToken struct {
	UserID      string `json:"user_id"`
	DeviceToken string `json:"device_token"`
	BundleID    string `json:"bundle_id"`
	Environment string `json:"environment"` // "sandbox" | "production"
}

// ParseDeviceToken decodes one mbta-device-tokens message into
// (token, entry-or-nil, ok). A nil entry means delete (tombstone). ok=false
// means the message is unusable and should be skipped.
func ParseDeviceToken(key, value []byte) (token string, entry *DeviceToken, ok bool) {
	if len(key) == 0 {
		return "", nil, false
	}
	token = string(key)
	if value == nil {
		return token, nil, true // tombstone -> delete
	}
	var d DeviceToken
	if err := json.Unmarshal(value, &d); err != nil {
		return "", nil, false
	}
	if d.UserID == "" {
		return "", nil, false
	}
	if d.DeviceToken == "" {
		d.DeviceToken = token
	}
	return token, &d, true
}
