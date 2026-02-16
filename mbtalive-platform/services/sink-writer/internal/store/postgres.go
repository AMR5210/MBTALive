// Package store owns sink-writer's Postgres/TimescaleDB access, including its
// own migrations - this service is the only writer to these tables, so it
// owns their schema rather than depending on a bootstrap step elsewhere.
package store

import (
	"context"
	"database/sql"
	"embed"
	"errors"
	"fmt"
	"time"

	"github.com/golang-migrate/migrate/v4"
	pgx5migrate "github.com/golang-migrate/migrate/v4/database/pgx/v5"
	"github.com/golang-migrate/migrate/v4/source/iofs"
	"github.com/jackc/pgx/v5/pgxpool"
	_ "github.com/jackc/pgx/v5/stdlib" // registers the "pgx/v5" database/sql driver Migrate uses
)

//go:embed migrations/*.sql
var migrationsFS embed.FS

type Store struct {
	pool *pgxpool.Pool
	dsn  string
}

func Connect(ctx context.Context, dsn string) (*Store, error) {
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		return nil, err
	}
	return &Store{pool: pool, dsn: dsn}, nil
}

func (s *Store) Close() {
	s.pool.Close()
}

// Migrate applies every pending migration under migrations/ via
// golang-migrate, tracked in a schema_migrations table it manages - giving
// versioned, reversible schema changes against live data (see
// 0001_init.up.sql / 0001_init.down.sql), rather than a
// CREATE-TABLE-IF-NOT-EXISTS file re-run on every startup with no version
// history.
//
// golang-migrate's database driver interface speaks database/sql, not
// pgxpool, so this opens its own short-lived *sql.DB over the same DSN
// purely for the duration of the migration; every other method on Store
// still goes through pool.
func (s *Store) Migrate(ctx context.Context) error {
	sourceDriver, err := iofs.New(migrationsFS, "migrations")
	if err != nil {
		return fmt.Errorf("migrate: load embedded migrations: %w", err)
	}

	db, err := sql.Open("pgx/v5", s.dsn)
	if err != nil {
		return fmt.Errorf("migrate: open db: %w", err)
	}
	defer db.Close()
	if err := db.PingContext(ctx); err != nil {
		return fmt.Errorf("migrate: ping db: %w", err)
	}

	dbDriver, err := pgx5migrate.WithInstance(db, &pgx5migrate.Config{})
	if err != nil {
		return fmt.Errorf("migrate: init driver: %w", err)
	}

	m, err := migrate.NewWithInstance("iofs", sourceDriver, "pgx5", dbDriver)
	if err != nil {
		return fmt.Errorf("migrate: init migrator: %w", err)
	}

	if err := m.Up(); err != nil && !errors.Is(err, migrate.ErrNoChange) {
		return fmt.Errorf("migrate: apply: %w", err)
	}
	return nil
}

func (s *Store) InsertDelayEvent(ctx context.Context, routeID, tripID, stopID string, directionID int, scheduled, predicted time.Time, delaySeconds int, severity string) error {
	_, err := s.pool.Exec(ctx, `
		INSERT INTO delay_events (time, route_id, trip_id, stop_id, direction_id, scheduled_time, predicted_time, delay_seconds, severity)
		VALUES (now(), $1, $2, $3, $4, $5, $6, $7, $8)
	`, routeID, tripID, stopID, directionID, scheduled, predicted, delaySeconds, severity)
	return err
}

// RecordObservedArrival dedups via ON CONFLICT DO NOTHING keyed on
// (day, trip_id, stop_id) - safe under concurrent sink-writer replicas and
// under Kafka's at-least-once redelivery of the same record.
func (s *Store) RecordObservedArrival(ctx context.Context, routeID, tripID, stopID string, seenAt time.Time) error {
	_, err := s.pool.Exec(ctx, `
		INSERT INTO observed_arrivals (day, route_id, trip_id, stop_id, first_seen_at)
		VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT (day, trip_id, stop_id) DO NOTHING
	`, seenAt.UTC().Format("2006-01-02"), routeID, tripID, stopID, seenAt)
	return err
}
