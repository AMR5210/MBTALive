CREATE TABLE IF NOT EXISTS delay_events (
    time            TIMESTAMPTZ      NOT NULL,
    route_id        TEXT             NOT NULL,
    trip_id         TEXT             NOT NULL,
    stop_id         TEXT             NOT NULL,
    direction_id    SMALLINT         NOT NULL,
    scheduled_time  TIMESTAMPTZ      NOT NULL,
    predicted_time  TIMESTAMPTZ      NOT NULL,
    delay_seconds   INTEGER          NOT NULL,
    severity        TEXT             NOT NULL
);

SELECT create_hypertable('delay_events', 'time', if_not_exists => TRUE);
CREATE INDEX IF NOT EXISTS delay_events_route_idx ON delay_events (route_id, time DESC);

-- Every (trip, stop) prediction sink-writer has seen today, deduped by the
-- PRIMARY KEY rather than an in-memory set - this is what makes it safe to
-- run more than one sink-writer replica: ON CONFLICT DO NOTHING means the
-- same arrival landing in two replicas (Kafka consumer group rebalance
-- mid-flight) is a no-op the second time, not a double count.
CREATE TABLE IF NOT EXISTS observed_arrivals (
    day           DATE        NOT NULL,
    route_id      TEXT        NOT NULL,
    trip_id       TEXT        NOT NULL,
    stop_id       TEXT        NOT NULL,
    first_seen_at TIMESTAMPTZ NOT NULL,
    PRIMARY KEY (day, trip_id, stop_id)
);

SELECT create_hypertable('observed_arrivals', 'day', if_not_exists => TRUE);
CREATE INDEX IF NOT EXISTS observed_arrivals_route_idx ON observed_arrivals (route_id, day DESC);

-- Powers the app's "Insights" tab: on-time % per route over the last 30 days.
-- Denominator is every observed arrival; numerator is every observed arrival
-- that did NOT also produce a delay_events row for the same trip/stop/day -
-- avoids sink-writer having to maintain its own running counters.
CREATE OR REPLACE VIEW on_time_performance_30d AS
SELECT
    oa.route_id,
    COUNT(*) FILTER (WHERE de.trip_id IS NULL)::float / NULLIF(COUNT(*), 0) AS on_time_pct
FROM observed_arrivals oa
LEFT JOIN delay_events de
    ON de.trip_id = oa.trip_id
   AND de.stop_id = oa.stop_id
   AND de.time::date = oa.day
WHERE oa.day >= CURRENT_DATE - INTERVAL '30 days'
GROUP BY oa.route_id;
