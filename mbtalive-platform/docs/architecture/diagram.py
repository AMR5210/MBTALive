"""Render the MBTALive architecture as a PNG using mingrammer/diagrams.

    pip install diagrams   (needs Graphviz: `brew install graphviz`)
    python diagram.py      -> architecture.png

Icons ship with the library, so there are no external shape packs to install.
"""
from diagrams import Diagram, Cluster, Edge
from diagrams.onprem.client import Users, Client
from diagrams.onprem.vcs import Github
from diagrams.onprem.ci import GithubActions
from diagrams.onprem.container import Docker
from diagrams.onprem.gitops import Argocd
from diagrams.onprem.iac import Terraform
from diagrams.onprem.queue import Kafka
from diagrams.onprem.database import PostgreSQL
from diagrams.onprem.inmemory import Redis
from diagrams.onprem.monitoring import Prometheus, Grafana
from diagrams.onprem.network import Envoy
from diagrams.onprem.security import Vault
from diagrams.generic.device import Mobile
from diagrams.generic.storage import Storage
from diagrams.saas.chat import Slack
from diagrams.k8s.compute import Pod
from diagrams.aws.compute import EKS
from diagrams.aws.storage import S3
from diagrams.aws.ml import Bedrock

graph_attr = {
    "fontsize": "22", "bgcolor": "white", "pad": "0.75",
    "rankdir": "TB",           # top-to-bottom flow: parallel services spread WIDE
    "splines": "ortho",        # right-angle routing like the reference
    "nodesep": "0.7",          # horizontal gap between peers in a tier
    "ranksep": "1.3",          # vertical gap between tiers
}

with Diagram("MBTALive", filename="architecture", outformat="png",
             show=False, direction="TB", graph_attr=graph_attr):

    with Cluster("Clients"):
        app = Mobile("iOS app")
        widget = Mobile("Widget + Live Activity")

    with Cluster("CI / CD  ·  GitOps  ·  IaC"):
        devs = Users("Developers")
        gh = Github("GitHub")
        gha = GithubActions("Actions\nbuild · test · sign")
        ghcr = Docker("GHCR")
        argo = Argocd("ArgoCD")
        tf = Terraform("Terraform\nEKS/GKE/kind")
        devs >> gh >> gha >> ghcr
        gh >> argo

    with Cluster("Kubernetes cluster  (Argo Rollouts)"):
        eks = EKS("substrate")
        envoy = Envoy("Envoy Gateway\n+ cert-manager")
        with Cluster("BFF + read APIs"):
            transit = Pod("transit-api (BFF)")
            insights = Pod("insights-api")
            account = Pod("account-service")
            llm = Pod("llm-gateway")
        with Cluster("Streaming pipeline"):
            ingest = Pod("ingestion")
            delay = Pod("delay-detector")
            sink = Pod("sink-writer")
        with Cluster("Notifiers"):
            commute = Pod("commute-notifier")
            pusher = Pod("apns-pusher")
        otel = Pod("OTel Collector")

    with Cluster("Data platform (in-cluster)"):
        kafka = Kafka("Kafka (Strimzi)")
        pg = PostgreSQL("Postgres / TimescaleDB")
        redis = Redis("Redis")
        minio = Storage("MinIO")
        vault = Vault("Vault + ESO")

    with Cluster("Observability"):
        prom = Prometheus("Prometheus")
        graf = Grafana("Grafana + Tempo")
        slack = Slack("Slack alerts")
        prom >> graf
        prom >> slack

    with Cluster("AWS managed"):
        s3 = S3("S3 backups")
        bedrock = Bedrock("Bedrock (Nova)")

    mbta = Client("MBTA v3 API")
    apns = Client("APNs")

    # request path
    [app, widget] >> envoy >> transit
    transit >> Edge(label="REST") >> mbta
    transit >> redis
    transit >> Edge(label="hot cache") >> kafka

    # data pipeline
    ingest >> Edge(label="SSE") >> mbta
    ingest >> kafka
    kafka >> [delay, sink]
    sink >> [pg, minio]
    insights >> pg
    [insights, llm] >> bedrock
    account >> pg
    # notifications flow through Kafka: llm-gateway + commute-notifier publish
    # to mbta-notifications, apns-pusher consumes and delivers to APNs
    [llm, commute] >> Edge(label="notifications") >> kafka
    kafka >> pusher >> apns
    pg >> Edge(style="dashed", label="backup") >> s3

    # secrets: Vault + External Secrets Operator inject into the app + pipeline
    vault >> Edge(style="dashed", label="secrets (ESO)") >> [transit, account, delay, llm]

    # observability + gitops (single dashed sync line, no long IaC crossing)
    otel >> prom >> [graf, slack]
    argo >> Edge(style="dashed", color="darkorange", label="sync") >> eks
