// Package store implements insights.Store against the Postgres/TimescaleDB
// tables sink-writer already populates (on_time_performance_30d,
// delay_events - see services/sink-writer/internal/store/migrations). This
// service never writes to them - read-only by convention, though it
// currently connects with the same mbtalive-db-credentials Secret
// sink-writer uses to write. A real production deployment would want a
// separate, read-only Postgres role instead of shared full-access
// credentials.
package store

import (
	"context"

	"github.com/jackc/pgx/v5/pgxpool"

	"mbtalive-platform/insights-api/internal/insights"
)

type Store struct {
	pool *pgxpool.Pool
}

func Connect(ctx context.Context, dsn string) (*Store, error) {
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		return nil, err
	}
	return &Store{pool: pool}, nil
}

func (s *Store) Close() {
	s.pool.Close()
}

func (s *Store) OnTimePerformance(ctx context.Context) ([]insights.RoutePerformance, error) {
	rows, err := s.pool.Query(ctx, `
		SELECT route_id, on_time_pct FROM on_time_performance_30d ORDER BY route_id
	`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var result []insights.RoutePerformance
	for rows.Next() {
		var p insights.RoutePerformance
		if err := rows.Scan(&p.RouteID, &p.OnTimePct); err != nil {
			return nil, err
		}
		result = append(result, p)
	}
	return result, rows.Err()
}

func (s *Store) RecentDelayEvents(ctx context.Context, routeID string, limit int) ([]insights.DelayEvent, error) {
	rows, err := s.pool.Query(ctx, `
		SELECT route_id, trip_id, stop_id, direction_id, delay_seconds, severity, time
		FROM delay_events
		WHERE route_id = $1
		ORDER BY time DESC
		LIMIT $2
	`, routeID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var result []insights.DelayEvent
	for rows.Next() {
		var e insights.DelayEvent
		if err := rows.Scan(&e.RouteID, &e.TripID, &e.StopID, &e.DirectionID, &e.DelaySeconds, &e.Severity, &e.Time); err != nil {
			return nil, err
		}
		result = append(result, e)
	}
	return result, rows.Err()
}
