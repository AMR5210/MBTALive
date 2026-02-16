// Command ingestion holds open SSE connections to MBTA's public streaming
// endpoints for every subway route and republishes each event onto Kafka,
// partitioned by route ID. It is the one place that talks to MBTA directly on
// this platform's behalf - everything downstream (delay-detector, sink-writer,
// llm-gateway) only ever talks to Kafka.
package main

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"syscall"
	"time"

	kafka "github.com/segmentio/kafka-go"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	otelmetric "go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/trace"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/leaderelection"
	"k8s.io/client-go/tools/leaderelection/resourcelock"

	"mbtalive-platform/ingestion/internal/config"
	"mbtalive-platform/ingestion/internal/kafkaproducer"
	"mbtalive-platform/ingestion/internal/mbta"
	"mbtalive-platform/ingestion/internal/telemetry"
)

type metrics struct {
	eventsPublished otelmetric.Int64Counter
	streamConnects  otelmetric.Int64Counter
}

func newMetrics() (*metrics, error) {
	meter := otel.Meter("mbtalive/ingestion")

	eventsPublished, err := meter.Int64Counter(
		"mbtalive_ingestion_events_published_total",
		otelmetric.WithDescription("MBTA events republished to Kafka, by stream and event type"),
	)
	if err != nil {
		return nil, err
	}

	streamConnects, err := meter.Int64Counter(
		"mbtalive_ingestion_stream_connects_total",
		otelmetric.WithDescription("Successful SSE connections established to MBTA, by stream"),
	)
	if err != nil {
		return nil, err
	}

	return &metrics{eventsPublished: eventsPublished, streamConnects: streamConnects}, nil
}

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	cfg := config.Load()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	shutdownTelemetry, err := telemetry.Setup(ctx, "mbtalive-ingestion", cfg.OTLPEndpoint)
	if err != nil {
		logger.Error("failed to set up telemetry", "err", err)
		os.Exit(1)
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = shutdownTelemetry(shutdownCtx)
	}()

	m, err := newMetrics()
	if err != nil {
		logger.Error("failed to create metrics", "err", err)
		os.Exit(1)
	}
	tracer := otel.Tracer("mbtalive/ingestion")

	// Health endpoint runs on every replica (leader and standby) so probes pass
	// and a standby is always ready to take over.
	go serveHealth(cfg.HTTPAddr, logger)

	// The SSE->Kafka work is the "active" role. Exactly one replica does it (see
	// runStreams); leader election picks which one and fails it over.
	runActive := func(runCtx context.Context) {
		runStreams(runCtx, logger, cfg, m, tracer)
	}
	runWithLeaderElection(ctx, logger, cfg, runActive)

	logger.Info("shutting down")
}

// runStreams opens the MBTA SSE streams and republishes events to Kafka until
// ctx is cancelled (process shutdown, or leadership lost). Kafka producers are
// created per activation, so a standby holds no upstream connections until it
// actually becomes leader.
func runStreams(ctx context.Context, logger *slog.Logger, cfg config.Config, m *metrics, tracer trace.Tracer) {
	predictionsProducer := kafkaproducer.New(cfg.KafkaBrokers(), cfg.KafkaTopicPredictions)
	vehiclesProducer := kafkaproducer.New(cfg.KafkaBrokers(), cfg.KafkaTopicVehicles)
	alertsProducer := kafkaproducer.New(cfg.KafkaBrokers(), cfg.KafkaTopicAlerts)
	defer predictionsProducer.Close()
	defer vehiclesProducer.Close()
	defer alertsProducer.Close()

	httpClient := &http.Client{Timeout: 0} // SSE connections are long-lived by design; no client timeout

	streams := []*mbta.Stream{
		{
			Name:       "predictions",
			BaseURL:    cfg.MBTABaseURL,
			APIKey:     cfg.MBTAAPIKey,
			Path:       "/predictions",
			Query:      url.Values{"filter[route_type]": {cfg.RouteTypes}, "include": {"trip,schedule"}},
			HTTPClient: httpClient,
			Logger:     logger,
			OnEvent:    handlePredictionEvent(ctx, logger, tracer, m, predictionsProducer),
			OnState:    connectionStateHandler(logger, m, "predictions"),
		},
		{
			Name:       "vehicles",
			BaseURL:    cfg.MBTABaseURL,
			APIKey:     cfg.MBTAAPIKey,
			Path:       "/vehicles",
			Query:      url.Values{"filter[route_type]": {cfg.RouteTypes}},
			HTTPClient: httpClient,
			Logger:     logger,
			OnEvent:    handleVehicleEvent(ctx, logger, tracer, m, vehiclesProducer),
			OnState:    connectionStateHandler(logger, m, "vehicles"),
		},
		{
			Name:       "alerts",
			BaseURL:    cfg.MBTABaseURL,
			APIKey:     cfg.MBTAAPIKey,
			Path:       "/alerts",
			Query:      url.Values{"filter[route_type]": {cfg.RouteTypes}, "filter[activity]": {"BOARD,EXIT,RIDE"}},
			HTTPClient: httpClient,
			Logger:     logger,
			OnEvent:    handleAlertEvent(ctx, logger, tracer, m, alertsProducer),
			OnState:    connectionStateHandler(logger, m, "alerts"),
		},
	}

	for _, s := range streams {
		go s.Run(ctx)
	}

	<-ctx.Done()
	logger.Info("stopping streams; flushing in-flight Kafka writes")
	// Give in-flight Kafka writes a moment to flush before the deferred Close() calls run.
	time.Sleep(2 * time.Second)
}

// runWithLeaderElection runs work while this pod holds the ingestion Lease.
// Out of cluster (local dev) or with LEADER_ELECTION=false it just runs work
// directly - a single instance, no coordination.
func runWithLeaderElection(ctx context.Context, logger *slog.Logger, cfg config.Config, work func(context.Context)) {
	if !cfg.LeaderElection {
		logger.Info("leader election disabled; running as the sole active instance")
		work(ctx)
		return
	}
	restCfg, err := rest.InClusterConfig()
	if err != nil {
		logger.Warn("no in-cluster config; running without leader election", "err", err)
		work(ctx)
		return
	}
	client, err := kubernetes.NewForConfig(restCfg)
	if err != nil {
		logger.Error("failed to build kubernetes client", "err", err)
		os.Exit(1)
	}
	id := cfg.PodName
	if id == "" {
		id, _ = os.Hostname()
	}
	lock := &resourcelock.LeaseLock{
		LeaseMeta:  metav1.ObjectMeta{Name: cfg.LeaseName, Namespace: cfg.Namespace},
		Client:     client.CoordinationV1(),
		LockConfig: resourcelock.ResourceLockConfig{Identity: id},
	}
	logger.Info("joining leader election", "lease", cfg.LeaseName, "namespace", cfg.Namespace, "id", id)
	leaderelection.RunOrDie(ctx, leaderelection.LeaderElectionConfig{
		Lock:            lock,
		ReleaseOnCancel: true, // release the Lease on graceful shutdown so a standby takes over immediately
		LeaseDuration:   15 * time.Second,
		RenewDeadline:   10 * time.Second,
		RetryPeriod:     2 * time.Second,
		Callbacks: leaderelection.LeaderCallbacks{
			OnStartedLeading: func(c context.Context) {
				logger.Info("acquired leadership; starting SSE ingestion", "id", id)
				work(c)
			},
			OnStoppedLeading: func() {
				logger.Info("lost leadership; standing by", "id", id)
			},
			OnNewLeader: func(identity string) {
				if identity != id {
					logger.Info("standing by; current leader is elsewhere", "leader", identity)
				}
			},
		},
	})
}

func connectionStateHandler(logger *slog.Logger, m *metrics, name string) func(bool) {
	return func(connected bool) {
		logger.Info("stream state", "stream", name, "connected", connected)
		if connected {
			m.streamConnects.Add(context.Background(), 1, otelmetric.WithAttributes(attribute.String("stream", name)))
		}
	}
}

func handlePredictionEvent(ctx context.Context, logger *slog.Logger, tracer trace.Tracer, m *metrics, producer *kafkaproducer.Producer) func(mbta.StreamEvent) {
	return func(evt mbta.StreamEvent) {
		publishResources(ctx, logger, tracer, m, "predictions", producer, evt, func(r mbta.Resource) string {
			if id := r.RouteID(); id != "" {
				return id
			}
			return "unrouted"
		})
	}
}

func handleVehicleEvent(ctx context.Context, logger *slog.Logger, tracer trace.Tracer, m *metrics, producer *kafkaproducer.Producer) func(mbta.StreamEvent) {
	return func(evt mbta.StreamEvent) {
		publishResources(ctx, logger, tracer, m, "vehicles", producer, evt, func(r mbta.Resource) string {
			if id := r.RouteID(); id != "" {
				return id
			}
			return "unrouted"
		})
	}
}

func handleAlertEvent(ctx context.Context, logger *slog.Logger, tracer trace.Tracer, m *metrics, producer *kafkaproducer.Producer) func(mbta.StreamEvent) {
	return func(evt mbta.StreamEvent) {
		publishResources(ctx, logger, tracer, m, "alerts", producer, evt, func(r mbta.Resource) string {
			var attrs mbta.AlertAttributes
			if err := json.Unmarshal(r.Attributes, &attrs); err != nil {
				return "unrouted"
			}
			return mbta.RouteKeyForAlert(attrs)
		})
	}
}

// publishResources handles reset (many resources), add/update (one resource),
// and remove (id/type refs only) uniformly, keying each Kafka message by route.
func publishResources(ctx context.Context, logger *slog.Logger, tracer trace.Tracer, m *metrics, streamName string, producer *kafkaproducer.Producer, evt mbta.StreamEvent, routeKeyFn func(mbta.Resource) string) {
	now := time.Now().UTC()

	for _, r := range evt.Resources {
		resource := r
		env := mbta.Envelope{EventType: evt.Type, RouteID: routeKeyFn(resource), Resource: &resource, IngestedAt: now}
		publishEnvelope(ctx, logger, tracer, m, streamName, producer, env)
	}
	for _, removed := range evt.Removed {
		ref := removed
		env := mbta.Envelope{EventType: evt.Type, RouteID: "unrouted", Removed: &ref, IngestedAt: now}
		publishEnvelope(ctx, logger, tracer, m, streamName, producer, env)
	}
}

func publishEnvelope(ctx context.Context, logger *slog.Logger, tracer trace.Tracer, m *metrics, streamName string, producer *kafkaproducer.Producer, env mbta.Envelope) {
	// This span is the root of every trace in the platform: there's no
	// incoming trace context from MBTA, so it starts here and rides the
	// Kafka message (via the injected "traceparent" header) into
	// delay-detector, sink-writer, and llm-gateway's spans downstream.
	spanCtx, span := tracer.Start(ctx, "ingestion.publish",
		trace.WithAttributes(
			attribute.String("stream", streamName),
			attribute.String("route_id", env.RouteID),
			attribute.String("event_type", string(env.EventType)),
		),
	)
	defer span.End()

	payload, err := env.Marshal()
	if err != nil {
		span.RecordError(err)
		logger.Error("failed to marshal envelope", "err", err)
		return
	}

	var headers []kafka.Header
	otel.GetTextMapPropagator().Inject(spanCtx, telemetry.KafkaHeaderCarrier{Headers: &headers})

	if err := producer.PublishWithHeaders(spanCtx, env.RouteID, payload, headers); err != nil {
		span.RecordError(err)
		logger.Error("failed to publish to kafka", "route", env.RouteID, "err", err)
		return
	}

	m.eventsPublished.Add(spanCtx, 1, otelmetric.WithAttributes(
		attribute.String("stream", streamName),
		attribute.String("event_type", string(env.EventType)),
	))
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
