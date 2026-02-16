"""Wires this service into the platform's observability stack - same design
as the Go services' internal/telemetry packages (see services/ingestion),
just in OTel's Python SDK. Traces and metrics both export via OTLP/gRPC to
the opentelemetry-collector Deployment.
"""

from opentelemetry import metrics, propagate, trace
from opentelemetry.exporter.otlp.proto.grpc.metric_exporter import OTLPMetricExporter
from opentelemetry.exporter.otlp.proto.grpc.trace_exporter import OTLPSpanExporter
from opentelemetry.propagators.textmap import Getter, Setter
from opentelemetry.trace.propagation.tracecontext import TraceContextTextMapPropagator
from opentelemetry.sdk.metrics import MeterProvider
from opentelemetry.sdk.metrics.export import PeriodicExportingMetricReader
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor


def setup(service_name: str, otlp_endpoint: str) -> None:
    resource = Resource.create({"service.name": service_name})

    tracer_provider = TracerProvider(resource=resource)
    tracer_provider.add_span_processor(
        BatchSpanProcessor(OTLPSpanExporter(endpoint=otlp_endpoint, insecure=True))
    )
    trace.set_tracer_provider(tracer_provider)

    # Explicit rather than relying on the (also W3C-compatible) default
    # composite propagator - keeps this in lockstep with the Go services,
    # which all explicitly set propagation.TraceContext{}.
    propagate.set_global_textmap(TraceContextTextMapPropagator())

    meter_provider = MeterProvider(
        resource=resource,
        metric_readers=[PeriodicExportingMetricReader(OTLPMetricExporter(endpoint=otlp_endpoint, insecure=True))],
    )
    metrics.set_meter_provider(meter_provider)


class KafkaHeadersGetter(Getter):
    """Reads a W3C traceparent out of confluent_kafka's (key: str, value: bytes)
    header tuples - the Python-side counterpart to the Go services'
    KafkaHeaderCarrier, so a trace started in ingestion (Go) continues
    unbroken into this service."""

    def get(self, carrier, key):
        if not carrier:
            return None
        for k, v in carrier:
            if k == key:
                return [v.decode() if isinstance(v, bytes) else v]
        return None

    def keys(self, carrier):
        return [k for k, _ in (carrier or [])]


class KafkaHeadersSetter(Setter):
    """Writes a traceparent onto an outgoing confluent_kafka header list, so
    llm-gateway's own spans (e.g. calling Bedrock) are visible as part of the
    same trace if anything downstream ever needs to extract it again."""

    def set(self, carrier, key, value):
        carrier.append((key, value.encode()))


def extract_context(headers):
    return propagate.extract(headers or [], getter=KafkaHeadersGetter())


def inject_headers() -> list:
    headers: list = []
    propagate.inject(headers, setter=KafkaHeadersSetter())
    return headers
