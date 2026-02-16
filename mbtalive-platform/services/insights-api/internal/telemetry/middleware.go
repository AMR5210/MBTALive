package telemetry

import (
	"net/http"
	"time"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	otelmetric "go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/trace"
)

// Middleware wraps every request with a trace span and a request-duration
// histogram, without touching the tested handlers in internal/insights -
// same "core logic stays pure, instrumentation lives in the I/O layer
// around it" split used throughout this platform.
func Middleware(next http.Handler) (http.Handler, error) {
	tracer := otel.Tracer("mbtalive/insights-api")
	histogram, err := otel.Meter("mbtalive/insights-api").Float64Histogram(
		"insights_api_request_duration_seconds",
		otelmetric.WithDescription("HTTP request duration, by route and status code"),
	)
	if err != nil {
		return nil, err
	}

	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx, span := tracer.Start(r.Context(), r.Method+" "+r.URL.Path,
			trace.WithAttributes(attribute.String("http.route", r.URL.Path)),
		)
		defer span.End()

		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r.WithContext(ctx))

		histogram.Record(ctx, time.Since(start).Seconds(), otelmetric.WithAttributes(
			attribute.String("route", r.URL.Path),
			attribute.Int("status", rec.status),
		))
	})
	return handler, nil
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(status int) {
	r.status = status
	r.ResponseWriter.WriteHeader(status)
}
