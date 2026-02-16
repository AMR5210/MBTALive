// Package httpapi is the small control-plane the client talks to: register a
// Live Activity's push token (and the route/stop context we push for) and
// deregister it when the activity ends.
package httpapi

import (
	"encoding/json"
	"log/slog"
	"net/http"

	"mbtalive-platform/apns-pusher/internal/liveactivity/registry"
)

type Handler struct {
	reg    *registry.Registry
	logger *slog.Logger
}

func NewHandler(reg *registry.Registry, logger *slog.Logger) *Handler {
	return &Handler{reg: reg, logger: logger}
}

func (h *Handler) Routes(mux *http.ServeMux) {
	mux.HandleFunc("POST /v1/live-activity/registrations", h.register)
	mux.HandleFunc("DELETE /v1/live-activity/registrations/{activityID}", h.deregister)
}

func (h *Handler) register(w http.ResponseWriter, r *http.Request) {
	var reg registry.Registration
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8<<10)).Decode(&reg); err != nil {
		http.Error(w, "invalid JSON body", http.StatusBadRequest)
		return
	}
	if reg.ActivityID == "" || reg.PushToken == "" || reg.StopID == "" {
		http.Error(w, "activity_id, push_token and stop_id are required", http.StatusBadRequest)
		return
	}
	h.reg.Register(reg)
	h.logger.Info("registered live activity",
		"activity", reg.ActivityID, "stop", reg.StopID, "route", reg.RouteID, "direction", reg.DirectionID)
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(`{"status":"registered"}`))
}

func (h *Handler) deregister(w http.ResponseWriter, r *http.Request) {
	activityID := r.PathValue("activityID")
	if activityID == "" {
		http.Error(w, "activity id required", http.StatusBadRequest)
		return
	}
	existed := h.reg.Deregister(activityID)
	h.logger.Info("deregistered live activity", "activity", activityID, "existed", existed)
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(`{"status":"deregistered"}`))
}
