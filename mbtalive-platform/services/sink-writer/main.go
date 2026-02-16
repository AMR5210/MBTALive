// Command sink-writer is the platform's persistence layer: archives every raw
// Kafka record (predictions, vehicles, alerts) to the MinIO data lake as
// gzipped NDJSON, and writes mbta-delay-events into Postgres/TimescaleDB for
// the app's Insights tab. It never talks to MBTA directly - only Kafka,
// Postgres, and MinIO.
package main

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/minio/minio-go/v7"
	"github.com/minio/minio-go/v7/pkg/credentials"
	kafka "github.com/segmentio/kafka-go"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	otelmetric "go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/trace"

	"mbtalive-platform/sink-writer/internal/archiver"
	"mbtalive-platform/sink-writer/internal/config"
	"mbtalive-platform/sink-writer/internal/ingest"
	"mbtalive-platform/sink-writer/internal/kafkaio"
	"mbtalive-platform/sink-writer/internal/store"
	"mbtalive-platform/sink-writer/internal/telemetry"
	"mbtalive-platform/sink-writer/internal/wire"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	cfg := config.Load()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	shutdownTelemetry, err := telemetry.Setup(ctx, "mbtalive-sink-writer", cfg.OTLPEndpoint)
	if err != nil {
		logger.Error("failed to set up telemetry", "err", err)
		os.Exit(1)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = shutdownTelemetry(shutdownCtx)
	}()

	tracer := otel.Tracer("mbtalive/sink-writer")
	e2eLatency, err := otel.Meter("mbtalive/sink-writer").Float64Histogram(
		"mbtalive_e2e_latency_seconds",
		otelmetric.WithDescription("Time from the originating MBTA event's ingestion to a delay-event being durably persisted"),
	)
	if err != nil {
		logger.Error("failed to create e2e latency histogram", "err", err)
		os.Exit(1)
	}

	db, err := store.Connect(ctx, cfg.PostgresDSN)
	if err != nil {
		logger.Error("failed to connect to postgres", "err", err)
		os.Exit(1)
	}
	defer db.Close()
	if err := db.Migrate(ctx); err != nil {
		logger.Error("failed to run migrations", "err", err)
		os.Exit(1)
	}

	minioClient, err := minio.New(cfg.MinIOEndpoint, &minio.Options{
		Creds:  credentials.NewStaticV4(cfg.MinIOAccessKey, cfg.MinIOSecretKey, ""),
		Secure: cfg.MinIOUseSSL,
	})
	if err != nil {
		logger.Error("failed to create minio client", "err", err)
		os.Exit(1)
	}
	ensureBucket(ctx, minioClient, cfg.MinIOBucket, logger)

	archivers := map[string]*archiver.Archiver{
		cfg.TopicPredictions: archiver.New(minioClient, cfg.MinIOBucket, cfg.TopicPredictions, cfg.ArchiveBatchMaxRecords, cfg.ArchiveBatchMaxAge, logger),
		cfg.TopicVehicles:    archiver.New(minioClient, cfg.MinIOBucket, cfg.TopicVehicles, cfg.ArchiveBatchMaxRecords, cfg.ArchiveBatchMaxAge, logger),
		cfg.TopicAlerts:      archiver.New(minioClient, cfg.MinIOBucket, cfg.TopicAlerts, cfg.ArchiveBatchMaxRecords, cfg.ArchiveBatchMaxAge, logger),
		cfg.TopicDelayEvents: archiver.New(minioClient, cfg.MinIOBucket, cfg.TopicDelayEvents, cfg.ArchiveBatchMaxRecords, cfg.ArchiveBatchMaxAge, logger),
	}
	go runIdleFlushLoop(ctx, archivers, logger)

	go consumeRaw(ctx, logger, tracer, cfg, cfg.TopicPredictions, archivers[cfg.TopicPredictions], db, true)
	go consumeRaw(ctx, logger, tracer, cfg, cfg.TopicVehicles, archivers[cfg.TopicVehicles], db, false)
	go consumeRaw(ctx, logger, tracer, cfg, cfg.TopicAlerts, archivers[cfg.TopicAlerts], db, false)
	go consumeDelayEvents(ctx, logger, tracer, e2eLatency, cfg, archivers[cfg.TopicDelayEvents], db)

	go serveHealth(cfg.HTTPAddr, logger)

	<-ctx.Done()
	logger.Info("shutting down, flushing archivers")
	flushCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	for _, a := range archivers {
		_ = a.Flush(flushCtx)
	}
}

func ensureBucket(ctx context.Context, client *minio.Client, bucket string, logger *slog.Logger) {
	exists, err := client.BucketExists(ctx, bucket)
	if err != nil {
		logger.Error("failed to check bucket existence", "err", err)
		return
	}
	if !exists {
		if err := client.MakeBucket(ctx, bucket, minio.MakeBucketOptions{}); err != nil {
			logger.Error("failed to create bucket", "bucket", bucket, "err", err)
		}
	}
}

// consumeRaw archives every record on a raw topic; if trackArrivals is true
// (the predictions topic only), it also dedups observed arrivals into
// Postgres for the on-time-performance view.
func consumeRaw(ctx context.Context, logger *slog.Logger, tracer trace.Tracer, cfg config.Config, topic string, arc *archiver.Archiver, db *store.Store, trackArrivals bool) {
	reader := kafkaio.NewReader(cfg.KafkaBrokers(), topic, cfg.KafkaConsumerGroup)
	defer reader.Close()

	for ctx.Err() == nil {
		msg, err := reader.FetchMessage(ctx)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			logger.Error("kafka fetch failed", "topic", topic, "err", err)
			continue
		}

		// This is the last hop for raw topics - the span closes out the
		// trace ingestion started, visible in Tempo as "did this event make
		// it all the way to durable storage."
		msgCtx := otel.GetTextMapPropagator().Extract(ctx, telemetry.KafkaHeaderCarrier{Headers: &msg.Headers})
		_, span := tracer.Start(msgCtx, "sink-writer.archive", trace.WithAttributes(attribute.String("topic", topic)))

		if err := arc.Add(ctx, msg.Value); err != nil {
			span.RecordError(err)
			logger.Error("archive failed", "topic", topic, "err", err)
		}

		if trackArrivals {
			recordArrivalIfObserved(ctx, logger, db, msg)
		}
		span.End()

		if err := reader.CommitMessages(ctx, msg); err != nil {
			logger.Error("commit failed", "topic", topic, "err", err)
		}
	}
}

func recordArrivalIfObserved(ctx context.Context, logger *slog.Logger, db *store.Store, msg kafka.Message) {
	var env wire.RawEnvelope
	if err := json.Unmarshal(msg.Value, &env); err != nil {
		return
	}
	tripID, stopID, ok := ingest.ShouldRecordArrival(env)
	if !ok {
		return
	}
	if err := db.RecordObservedArrival(ctx, env.RouteID, tripID, stopID, env.IngestedAt); err != nil {
		logger.Error("failed to record observed arrival", "route", env.RouteID, "err", err)
	}
}

func consumeDelayEvents(ctx context.Context, logger *slog.Logger, tracer trace.Tracer, e2eLatency otelmetric.Float64Histogram, cfg config.Config, arc *archiver.Archiver, db *store.Store) {
	reader := kafkaio.NewReader(cfg.KafkaBrokers(), cfg.TopicDelayEvents, cfg.KafkaConsumerGroup)
	defer reader.Close()

	for ctx.Err() == nil {
		msg, err := reader.FetchMessage(ctx)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			logger.Error("kafka fetch failed", "topic", cfg.TopicDelayEvents, "err", err)
			continue
		}

		msgCtx := otel.GetTextMapPropagator().Extract(ctx, telemetry.KafkaHeaderCarrier{Headers: &msg.Headers})
		_, span := tracer.Start(msgCtx, "sink-writer.persist-delay-event")

		if err := arc.Add(ctx, msg.Value); err != nil {
			span.RecordError(err)
			logger.Error("archive failed", "topic", cfg.TopicDelayEvents, "err", err)
		}

		var evt wire.DelayEvent
		if err := json.Unmarshal(msg.Value, &evt); err != nil {
			span.RecordError(err)
			logger.Error("failed to decode delay event", "err", err)
		} else if err := db.InsertDelayEvent(ctx, evt.RouteID, evt.TripID, evt.StopID, evt.DirectionID, evt.ScheduledTime, evt.PredictedTime, evt.DelaySeconds, evt.Severity); err != nil {
			span.RecordError(err)
			logger.Error("failed to insert delay event", "route", evt.RouteID, "err", err)
		} else if !evt.IngestedAt.IsZero() {
			// This is the fullest end-to-end measurement in the platform:
			// original MBTA event -> ingestion -> delay-detector -> durably
			// persisted here. The dashboard's p99 SLO panel is this metric.
			e2eLatency.Record(msgCtx, time.Since(evt.IngestedAt).Seconds(), otelmetric.WithAttributes(
				attribute.String("stage", "sink-writer"),
			))
		}
		span.End()

		if err := reader.CommitMessages(ctx, msg); err != nil {
			logger.Error("commit failed", "topic", cfg.TopicDelayEvents, "err", err)
		}
	}
}

func runIdleFlushLoop(ctx context.Context, archivers map[string]*archiver.Archiver, logger *slog.Logger) {
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			for topic, a := range archivers {
				if err := a.FlushIfIdle(ctx); err != nil {
					logger.Error("idle flush failed", "topic", topic, "err", err)
				}
			}
		}
	}
}

func serveHealth(addr string, logger *slog.Logger) {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})
	logger.Info("health endpoint listening", "addr", addr)
	if err := http.ListenAndServe(addr, mux); err != nil {
		logger.Error("health server exited", "err", err)
	}
}
