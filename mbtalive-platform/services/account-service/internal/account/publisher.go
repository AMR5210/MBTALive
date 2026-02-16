package account

import (
	"context"
	"time"
)

// CommutePublisher emits commute changes so downstream services
// (commute-notifier) can maintain a materialized view of every rider's saved
// commute. Implemented by internal/commutepub. A nil publisher on the Handler
// means publishing is disabled - the mutation handlers simply skip it - so the
// service still runs fully without Kafka configured (local/kind).
type CommutePublisher interface {
	PublishUpsert(ctx context.Context, userID string, c Commute) error
	PublishDelete(ctx context.Context, commuteID string) error
}

// SetCommutePublisher wires an optional publisher after construction, keeping
// NewHandler's signature free of it.
func (h *Handler) SetCommutePublisher(p CommutePublisher) {
	h.publisher = p
}

// publishCommuteUpsert/Delete are best-effort: Postgres is the source of
// truth, so a failed publish is logged (the notifier rehydrates from the
// compacted topic anyway) rather than failing the user's request. Detached
// from the request's cancellation (WithoutCancel) so a client disconnect
// mid-flight doesn't abort the publish, but keeps the trace context and is
// time-bounded so a Kafka outage can't hang the response.
func (h *Handler) publishCommuteUpsert(ctx context.Context, userID string, c Commute) {
	if h.publisher == nil {
		return
	}
	pubCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 3*time.Second)
	defer cancel()
	if err := h.publisher.PublishUpsert(pubCtx, userID, c); err != nil {
		h.logger.Warn("publish commute upsert failed", "err", err, "commute_id", c.ID)
	}
}

func (h *Handler) publishCommuteDelete(ctx context.Context, commuteID string) {
	if h.publisher == nil {
		return
	}
	pubCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 3*time.Second)
	defer cancel()
	if err := h.publisher.PublishDelete(pubCtx, commuteID); err != nil {
		h.logger.Warn("publish commute delete failed", "err", err, "commute_id", commuteID)
	}
}
