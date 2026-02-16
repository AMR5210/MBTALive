// Package archiver batches raw Kafka records into gzipped NDJSON objects and
// uploads them to the MinIO data lake, partitioned by ingestion date (not by
// route - with only ~12 routes across 3 topics, per-route partitioning would
// fragment into too many small objects; route_id stays queryable as a field
// inside each line instead).
package archiver

import (
	"bytes"
	"compress/gzip"
	"context"
	"fmt"
	"log/slog"
	"sync"
	"time"

	"github.com/minio/minio-go/v7"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	otelmetric "go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/metric/noop"
)

type Archiver struct {
	client *minio.Client
	bucket string
	topic  string
	logger *slog.Logger

	maxRecords int
	maxAge     time.Duration

	mu        sync.Mutex
	buf       bytes.Buffer
	count     int
	lastFlush time.Time

	recordsArchived otelmetric.Int64Counter
}

func New(client *minio.Client, bucket, topic string, maxRecords int, maxAge time.Duration, logger *slog.Logger) *Archiver {
	recordsArchived, err := otel.Meter("mbtalive/sink-writer").Int64Counter(
		"mbtalive_sink_writer_records_archived_total",
		otelmetric.WithDescription("Records flushed to the MinIO data lake, by topic"),
	)
	if err != nil {
		recordsArchived = noop.Int64Counter{} // instrument creation only fails on invalid config, never at runtime
	}

	return &Archiver{
		client:          client,
		bucket:          bucket,
		topic:           topic,
		logger:          logger,
		maxRecords:      maxRecords,
		maxAge:          maxAge,
		lastFlush:       time.Now(),
		recordsArchived: recordsArchived,
	}
}

// Add appends one record's raw JSON bytes and flushes if the batch is full.
func (a *Archiver) Add(ctx context.Context, line []byte) error {
	a.mu.Lock()
	a.buf.Write(line)
	a.buf.WriteByte('\n')
	a.count++
	shouldFlush := a.count >= a.maxRecords
	a.mu.Unlock()

	if shouldFlush {
		return a.Flush(ctx)
	}
	return nil
}

// FlushIfIdle is called on a ticker so low-volume topics (e.g. alerts) still
// get flushed within maxAge even without hitting maxRecords.
func (a *Archiver) FlushIfIdle(ctx context.Context) error {
	a.mu.Lock()
	idle := a.count > 0 && time.Since(a.lastFlush) >= a.maxAge
	a.mu.Unlock()
	if !idle {
		return nil
	}
	return a.Flush(ctx)
}

func (a *Archiver) Flush(ctx context.Context) error {
	a.mu.Lock()
	if a.count == 0 {
		a.mu.Unlock()
		return nil
	}
	data := a.buf.Bytes()
	dataCopy := make([]byte, len(data))
	copy(dataCopy, data)
	flushedCount := a.count
	a.buf.Reset()
	a.count = 0
	a.lastFlush = time.Now()
	a.mu.Unlock()

	a.recordsArchived.Add(ctx, int64(flushedCount), otelmetric.WithAttributes(attribute.String("topic", a.topic)))

	var gzBuf bytes.Buffer
	gw := gzip.NewWriter(&gzBuf)
	if _, err := gw.Write(dataCopy); err != nil {
		return fmt.Errorf("gzip write: %w", err)
	}
	if err := gw.Close(); err != nil {
		return fmt.Errorf("gzip close: %w", err)
	}

	now := time.Now().UTC()
	key := fmt.Sprintf("raw/%s/year=%04d/month=%02d/day=%02d/%d.ndjson.gz",
		a.topic, now.Year(), now.Month(), now.Day(), now.UnixNano())

	_, err := a.client.PutObject(ctx, a.bucket, key, bytes.NewReader(gzBuf.Bytes()), int64(gzBuf.Len()), minio.PutObjectOptions{
		ContentType:     "application/x-ndjson",
		ContentEncoding: "gzip",
	})
	if err != nil {
		return fmt.Errorf("put object %s: %w", key, err)
	}
	a.logger.Info("archived batch", "topic", a.topic, "key", key, "bytes", gzBuf.Len())
	return nil
}
