// Package store implements account.Store against Postgres (the same
// CloudNativePG cluster sink-writer/insights-api use - new tables, not a new
// datastore). This service owns and migrates its own schema, same reasoning
// as sink-writer owning delay_events/observed_arrivals.
package store

import (
	"context"
	"database/sql"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/golang-migrate/migrate/v4"
	pgx5migrate "github.com/golang-migrate/migrate/v4/database/pgx/v5"
	"github.com/golang-migrate/migrate/v4/source/iofs"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	_ "github.com/jackc/pgx/v5/stdlib" // registers the "pgx/v5" database/sql driver Migrate uses

	"mbtalive-platform/account-service/internal/account"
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
// history. Same mechanism as sink-writer's Store.Migrate.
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

func (s *Store) UpsertUser(ctx context.Context, provider, subject, email string) (string, error) {
	newID := uuid.NewString()
	var id string
	err := s.pool.QueryRow(ctx, `
		INSERT INTO users (id, provider, provider_sub, email)
		VALUES ($1, $2, $3, $4)
		ON CONFLICT (provider, provider_sub) DO UPDATE SET email = EXCLUDED.email
		RETURNING id
	`, newID, provider, subject, nullable(email)).Scan(&id)
	if err != nil {
		return "", err
	}
	return id, nil
}

func (s *Store) SaveRefreshToken(ctx context.Context, tokenHash, userID string, issuedAt, expiresAt time.Time) error {
	_, err := s.pool.Exec(ctx, `
		INSERT INTO refresh_tokens (token_hash, user_id, issued_at, expires_at)
		VALUES ($1, $2, $3, $4)
	`, tokenHash, userID, issuedAt, expiresAt)
	return err
}

// ConsumeRefreshToken is a single atomic UPDATE ... RETURNING: it checks
// validity and marks the token revoked in one statement, so two concurrent
// requests presenting the same (possibly stolen/replayed) token can't both
// read "still valid" before either write commits.
func (s *Store) ConsumeRefreshToken(ctx context.Context, tokenHash string) (string, error) {
	var userID string
	err := s.pool.QueryRow(ctx, `
		UPDATE refresh_tokens
		SET revoked_at = now()
		WHERE token_hash = $1 AND revoked_at IS NULL AND expires_at > now()
		RETURNING user_id
	`, tokenHash).Scan(&userID)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", errors.New("refresh token invalid, expired, or already used")
	}
	if err != nil {
		return "", err
	}
	return userID, nil
}

func (s *Store) ListCommutes(ctx context.Context, userID string) ([]account.Commute, error) {
	rows, err := s.pool.Query(ctx, `
		SELECT id, name, route_id, route_name, stop_id, stop_name, direction_id, direction_name,
		       arrival_hour, arrival_minute, total_travel_minutes, notify_minutes_before,
		       active_days, is_enabled, live_activity_window, created_at, updated_at
		FROM commutes WHERE user_id = $1 ORDER BY created_at
	`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var result []account.Commute
	for rows.Next() {
		c, err := scanCommute(rows)
		if err != nil {
			return nil, err
		}
		result = append(result, c)
	}
	return result, rows.Err()
}

func (s *Store) CreateCommute(ctx context.Context, userID string, c account.Commute) (account.Commute, error) {
	windowJSON, err := marshalWindow(c.LiveActivityWindow)
	if err != nil {
		return account.Commute{}, err
	}

	var ownerID string
	err = s.pool.QueryRow(ctx, `SELECT user_id FROM commutes WHERE id = $1`, c.ID).Scan(&ownerID)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		_, err = s.pool.Exec(ctx, `
			INSERT INTO commutes (id, user_id, name, route_id, route_name, stop_id, stop_name,
			                       direction_id, direction_name, arrival_hour, arrival_minute,
			                       total_travel_minutes, notify_minutes_before, active_days,
			                       is_enabled, live_activity_window, created_at, updated_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18)
		`, c.ID, userID, c.Name, c.RouteID, c.RouteName, c.StopID, c.StopName,
			c.DirectionID, c.DirectionName, c.ArrivalHour, c.ArrivalMinute,
			c.TotalTravelMinutes, c.NotifyMinutesBefore, encodeDays(c.ActiveDays),
			c.IsEnabled, windowJSON, createdAtOrNow(c.CreatedAt), c.UpdatedAt)
		if err != nil {
			return account.Commute{}, err
		}
		return c, nil
	case err != nil:
		return account.Commute{}, err
	case ownerID != userID:
		return account.Commute{}, account.ErrConflict
	default:
		// Same user retrying an already-applied create - idempotent no-op,
		// return what's stored rather than re-writing it.
		return s.getCommute(ctx, c.ID)
	}
}

func (s *Store) UpdateCommute(ctx context.Context, userID string, c account.Commute) (account.Commute, error) {
	windowJSON, err := marshalWindow(c.LiveActivityWindow)
	if err != nil {
		return account.Commute{}, err
	}

	tag, err := s.pool.Exec(ctx, `
		UPDATE commutes SET
			name = $1, route_id = $2, route_name = $3, stop_id = $4, stop_name = $5,
			direction_id = $6, direction_name = $7, arrival_hour = $8, arrival_minute = $9,
			total_travel_minutes = $10, notify_minutes_before = $11, active_days = $12,
			is_enabled = $13, live_activity_window = $14, updated_at = $15
		WHERE id = $16 AND user_id = $17
	`, c.Name, c.RouteID, c.RouteName, c.StopID, c.StopName,
		c.DirectionID, c.DirectionName, c.ArrivalHour, c.ArrivalMinute,
		c.TotalTravelMinutes, c.NotifyMinutesBefore, encodeDays(c.ActiveDays),
		c.IsEnabled, windowJSON, c.UpdatedAt, c.ID, userID)
	if err != nil {
		return account.Commute{}, err
	}
	if tag.RowsAffected() == 0 {
		return account.Commute{}, account.ErrNotFound
	}
	return c, nil
}

func (s *Store) DeleteCommute(ctx context.Context, userID, id string) error {
	tag, err := s.pool.Exec(ctx, `DELETE FROM commutes WHERE id = $1 AND user_id = $2`, id, userID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return account.ErrNotFound
	}
	return nil
}

func (s *Store) getCommute(ctx context.Context, id string) (account.Commute, error) {
	row := s.pool.QueryRow(ctx, `
		SELECT id, name, route_id, route_name, stop_id, stop_name, direction_id, direction_name,
		       arrival_hour, arrival_minute, total_travel_minutes, notify_minutes_before,
		       active_days, is_enabled, live_activity_window, created_at, updated_at
		FROM commutes WHERE id = $1
	`, id)
	return scanCommute(row)
}

// rowScanner is satisfied by both pgx.Row and pgx.Rows.
type rowScanner interface {
	Scan(dest ...any) error
}

func scanCommute(row rowScanner) (account.Commute, error) {
	var c account.Commute
	var activeDays string
	var windowJSON []byte
	if err := row.Scan(
		&c.ID, &c.Name, &c.RouteID, &c.RouteName, &c.StopID, &c.StopName,
		&c.DirectionID, &c.DirectionName, &c.ArrivalHour, &c.ArrivalMinute,
		&c.TotalTravelMinutes, &c.NotifyMinutesBefore, &activeDays,
		&c.IsEnabled, &windowJSON, &c.CreatedAt, &c.UpdatedAt,
	); err != nil {
		return account.Commute{}, err
	}
	c.ActiveDays = decodeDays(activeDays)
	window, err := unmarshalWindow(windowJSON)
	if err != nil {
		return account.Commute{}, err
	}
	c.LiveActivityWindow = window
	return c, nil
}

func encodeDays(days []int) string {
	parts := make([]string, len(days))
	for i, d := range days {
		parts[i] = strconv.Itoa(d)
	}
	return strings.Join(parts, ",")
}

func decodeDays(raw string) []int {
	if raw == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	days := make([]int, 0, len(parts))
	for _, p := range parts {
		if n, err := strconv.Atoi(p); err == nil {
			days = append(days, n)
		}
	}
	return days
}

func marshalWindow(w *account.LiveActivityWindow) ([]byte, error) {
	if w == nil {
		return nil, nil
	}
	return json.Marshal(w)
}

func unmarshalWindow(raw []byte) (*account.LiveActivityWindow, error) {
	if len(raw) == 0 {
		return nil, nil
	}
	var w account.LiveActivityWindow
	if err := json.Unmarshal(raw, &w); err != nil {
		return nil, err
	}
	return &w, nil
}

// createdAtOrNow falls back to the current time if the caller didn't supply
// one (a zero time.Time) - the iOS client always sets it from
// CommuteModel.swift's dateCreated, but a well-formed request shouldn't be
// rejected over a missing timestamp that's only used for sort order.
func createdAtOrNow(t time.Time) time.Time {
	if t.IsZero() {
		return time.Now()
	}
	return t
}

func nullable(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}
