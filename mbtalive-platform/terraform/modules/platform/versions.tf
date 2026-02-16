# This module is the cloud-agnostic proof point: it contains no aws_* or google_*
# resources anywhere. Only Kubernetes/Helm providers, configured by whichever
# environment root module (environments/aws or environments/gke) instantiates it.
terraform {
  required_version = ">= 1.7.0"

  required_providers {
    helm = {
      source                = "hashicorp/helm"
      version               = "~> 2.13"
      configuration_aliases = [helm]
    }
    kubernetes = {
      source                = "hashicorp/kubernetes"
      version               = "~> 2.31"
      configuration_aliases = [kubernetes]
    }
    kubectl = {
      source                = "alekc/kubectl"
      version               = "~> 2.0"
      configuration_aliases = [kubectl]
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    vault = {
      source                = "hashicorp/vault"
      version               = "~> 5.0"
      configuration_aliases = [vault]
    }
    # Data-source only, no environment-specific connection config needed -
    # unlike helm/kubernetes/kubectl/vault above, this one doesn't need a
    # configuration_aliases passthrough. Used in backups.tf to fetch the
    # Barman Cloud Plugin's upstream install manifest at apply time, rather
    # than vendoring a copy that would silently drift from upstream.
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
    }
  }
}
