terraform {
  required_version = ">= 1.6.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }
}

locals {
  charts = {
    envoy_gateway  = "1.10.0"
    metrics_server = "3.14.0"
    prometheus     = "94.5.0"
    argocd         = "10.20.4"
    argocd_apps    = "2.0.10"
    argo_rollouts  = "2.43.12"
    loki           = "7.7.0"
    tempo          = "3.2.1"
    alloy          = "1.16.0"
    kyverno        = "3.10.0"
    sealed_secrets = "2.22.0"
    cert_manager   = "v1.21.4"
  }

  # Platform UIs published through the Gateway, one HTTPRoute each.
  routes = [
    { name = "grafana", namespace = "monitoring", host = "grafana", service = "kube-prometheus-stack-grafana", port = 80 },
    { name = "prometheus", namespace = "monitoring", host = "prometheus", service = "kube-prometheus-stack-prometheus", port = 9090 },
    { name = "argocd", namespace = "argocd", host = "argocd", service = "argocd-server", port = 80 },
    { name = "rollouts", namespace = "argo-rollouts", host = "rollouts", service = "argo-rollouts-dashboard", port = 3100 },
  ]
}

# Namespaces are created here, not by Helm, so labels and lifecycle stay in Terraform.
resource "kubernetes_namespace_v1" "this" {
  for_each = toset(["envoy-gateway-system", "monitoring", "argocd", "argo-rollouts", "kyverno", "cert-manager"])

  metadata {
    name = each.key
    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
    }
  }
}

# Gateway API entry point. Envoy Gateway's chart also installs the Gateway API CRDs.
# It replaced ingress-nginx, which the Kubernetes project retired in March 2026.
resource "helm_release" "envoy_gateway" {
  name       = "envoy-gateway"
  repository = "oci://docker.io/envoyproxy"
  chart      = "gateway-helm"
  version    = local.charts.envoy_gateway
  namespace  = kubernetes_namespace_v1.this["envoy-gateway-system"].metadata[0].name
  wait       = true
  timeout    = 600
}

# TLS for the Gateway. cert-manager signs the *.<base_domain> certificate with the lab
# CA, which scripts/lab_ca.sh creates once outside the repo. Installing that same CA in
# every cluster means a browser that trusts it (make trust-ca) keeps trusting a rebuilt
# lab. Like the sealing key, the private key also lands in local Terraform state.
locals {
  lab_ca_present = fileexists("${var.ca_dir}/tls.crt") && fileexists("${var.ca_dir}/tls.key")
}

resource "helm_release" "cert_manager" {
  name       = "cert-manager"
  repository = "https://charts.jetstack.io"
  chart      = "cert-manager"
  version    = local.charts.cert_manager
  namespace  = kubernetes_namespace_v1.this["cert-manager"].metadata[0].name
  wait       = true
  timeout    = 600

  values = [file("${path.module}/values/cert-manager.yaml")]

  # Its ServiceMonitor needs the Prometheus Operator CRDs.
  depends_on = [helm_release.kube_prometheus_stack]
}

resource "kubernetes_secret_v1" "lab_ca" {
  metadata {
    name      = "lab-ca"
    namespace = kubernetes_namespace_v1.this["cert-manager"].metadata[0].name
    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
    }
  }

  type = "kubernetes.io/tls"
  # Read only when present, so a missing CA reaches the precondition's message below.
  data = local.lab_ca_present ? {
    "tls.crt" = file("${var.ca_dir}/tls.crt")
    "tls.key" = file("${var.ca_dir}/tls.key")
  } : {}

  lifecycle {
    precondition {
      condition     = local.lab_ca_present
      error_message = "No lab CA in ca_dir: run ./scripts/lab_ca.sh first (make up does)."
    }
  }
}

# The lab's Gateway, its Envoy settings, TLS and the routes to the platform UIs. A local
# chart rather than kubernetes_manifest: those need the CRDs to exist at plan time.
resource "helm_release" "edge" {
  name      = "edge"
  chart     = "${path.module}/charts/edge"
  namespace = kubernetes_namespace_v1.this["envoy-gateway-system"].metadata[0].name
  wait      = true

  values = [yamlencode({
    mode               = var.edge_mode
    loadBalancerClass  = var.edge_load_balancer_class
    serviceAnnotations = var.edge_service_annotations
    baseDomain         = var.base_domain
    routes             = local.routes
    tls = {
      enabled   = true
      httpsPort = var.https_port
    }
  })]

  depends_on = [helm_release.envoy_gateway, helm_release.cert_manager, kubernetes_secret_v1.lab_ca, kubernetes_namespace_v1.this]
}

resource "helm_release" "metrics_server" {
  name       = "metrics-server"
  repository = "https://kubernetes-sigs.github.io/metrics-server"
  chart      = "metrics-server"
  version    = local.charts.metrics_server
  namespace  = "kube-system"

  # kind kubelets use self-signed certs, so kind needs this flag. Cloud clusters do not.
  set = var.metrics_server_insecure_tls ? [{
    name  = "args[0]"
    value = "--kubelet-insecure-tls"
  }] : []
}

resource "helm_release" "kube_prometheus_stack" {
  name       = "kube-prometheus-stack"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = local.charts.prometheus
  namespace  = kubernetes_namespace_v1.this["monitoring"].metadata[0].name
  timeout    = 900

  values = [templatefile("${path.module}/values/kube-prometheus-stack.yaml", {
    base_domain = var.base_domain
  })]

  set_sensitive = [{
    name  = "grafana.adminPassword"
    value = var.grafana_admin_password
  }]

  depends_on = [helm_release.envoy_gateway]
}

resource "helm_release" "argocd" {
  name       = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = local.charts.argocd
  namespace  = kubernetes_namespace_v1.this["argocd"].metadata[0].name
  timeout    = 600

  values = [templatefile("${path.module}/values/argocd.yaml", {
    base_domain = var.base_domain
  })]

  depends_on = [helm_release.envoy_gateway]
}

# Logs and traces next to metrics. Grafana (from kube-prometheus-stack) has Loki and
# Tempo data sources linked both ways: log line -> trace, trace -> logs, and latency
# exemplar -> trace.
resource "helm_release" "loki" {
  name       = "loki"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "loki"
  version    = local.charts.loki
  namespace  = kubernetes_namespace_v1.this["monitoring"].metadata[0].name
  timeout    = 600

  values = [file("${path.module}/values/loki.yaml")]
}

# The single-binary Tempo chart moved to the grafana-community repository.
resource "helm_release" "tempo" {
  name       = "tempo"
  repository = "https://grafana-community.github.io/helm-charts"
  chart      = "tempo"
  version    = local.charts.tempo
  namespace  = kubernetes_namespace_v1.this["monitoring"].metadata[0].name
  timeout    = 600

  values = [file("${path.module}/values/tempo.yaml")]

  # The metrics generator remote-writes service-graph metrics into Prometheus.
  depends_on = [helm_release.kube_prometheus_stack]
}

resource "helm_release" "alloy" {
  name       = "alloy"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = local.charts.alloy
  namespace  = kubernetes_namespace_v1.this["monitoring"].metadata[0].name
  timeout    = 600

  values = [file("${path.module}/values/alloy.yaml")]

  depends_on = [helm_release.loki]
}

# Argo Rollouts runs the canary for the prod overlay: it shifts traffic through
# the Gateway in steps (HTTPRoute weights, via the Gateway API plugin) and asks
# Prometheus whether the new version is healthy.
resource "helm_release" "argo_rollouts" {
  name       = "argo-rollouts"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-rollouts"
  version    = local.charts.argo_rollouts
  namespace  = kubernetes_namespace_v1.this["argo-rollouts"].metadata[0].name
  timeout    = 600

  values = [templatefile("${path.module}/values/argo-rollouts.yaml", {
    base_domain = var.base_domain
  })]

  # The controller's ServiceMonitor needs the Prometheus Operator CRDs.
  depends_on = [helm_release.envoy_gateway, helm_release.kube_prometheus_stack]
}

# The Argo CD Application is created through the argocd-apps chart. A raw
# kubernetes_manifest would fail at plan time because the CRD does not exist yet.
resource "helm_release" "argocd_apps" {
  name       = "argocd-apps"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = local.charts.argocd_apps
  namespace  = kubernetes_namespace_v1.this["argocd"].metadata[0].name

  values = [templatefile("${path.module}/values/argocd-apps.yaml", {
    repo_url = var.gitops_repo_url
    revision = var.gitops_revision
  })]

  # The Rollout, AnalysisTemplate, Kyverno policy and SealedSecret CRDs must exist before Argo CD
  # syncs, and the backup volume before the mlops app claims it.
  depends_on = [helm_release.argocd, helm_release.kube_prometheus_stack, helm_release.argo_rollouts, helm_release.kyverno, helm_release.sealed_secrets, kubernetes_persistent_volume_v1.backups]
}

# Kyverno verifies image signatures at admission. The policies themselves live in Git
# (platform/policies) and reach the cluster through the platform-policies Argo CD app.
resource "helm_release" "kyverno" {
  name       = "kyverno"
  repository = "https://kyverno.github.io/kyverno/"
  chart      = "kyverno"
  version    = local.charts.kyverno
  namespace  = kubernetes_namespace_v1.this["kyverno"].metadata[0].name
  timeout    = 600

  values = [file("${path.module}/values/kyverno.yaml")]

  # Its ServiceMonitor needs the Prometheus Operator CRDs.
  depends_on = [helm_release.kube_prometheus_stack]
}

# Sealed Secrets: encrypted Secrets that are safe to commit. The controller normally
# generates a new key per cluster, which would orphan every SealedSecret in Git after
# `make down && make up`. When scripts/sealing_key.sh has created the lab's keypair,
# it is installed first as the active key, so a rebuilt cluster decrypts the same files.
# The private key lands in Terraform state (local, git-ignored) as well as on disk.
locals {
  sealing_key_present = var.sealing_key_dir != "" && fileexists("${var.sealing_key_dir}/tls.key") && fileexists("${var.sealing_key_dir}/tls.crt")
}

resource "kubernetes_secret_v1" "sealing_key" {
  count = local.sealing_key_present ? 1 : 0

  metadata {
    name      = "sealed-secrets-key-homelab"
    namespace = "kube-system"
    labels = {
      "sealedsecrets.bitnami.com/sealed-secrets-key" = "active"
      "app.kubernetes.io/managed-by"                 = "terraform"
    }
  }

  type = "kubernetes.io/tls"
  data = {
    "tls.crt" = file("${var.sealing_key_dir}/tls.crt")
    "tls.key" = file("${var.sealing_key_dir}/tls.key")
  }
}

resource "helm_release" "sealed_secrets" {
  name       = "sealed-secrets"
  repository = "https://bitnami.github.io/sealed-secrets"
  chart      = "sealed-secrets"
  version    = local.charts.sealed_secrets
  namespace  = "kube-system"
  timeout    = 300

  values = [yamlencode({
    # The name and namespace kubeseal looks for by default.
    fullnameOverride = "sealed-secrets-controller"
    resources = {
      requests = { cpu = "20m", memory = "64Mi" }
      limits   = { memory = "256Mi" }
    }
  })]

  depends_on = [kubernetes_secret_v1.sealing_key]
}

# Where the MLflow backup CronJob (mlops/backup-cronjob.yaml) writes. On kind this is a
# folder on the machine running Docker, mounted into every node, so the archives
# outlive the cluster. The claim pre-binds it, so no other claim can take it. Pods only
# see a PersistentVolumeClaim, which the restricted Pod Security level allows; a hostPath
# volume in the pod spec would be refused.
resource "kubernetes_persistent_volume_v1" "backups" {
  count = var.backup_node_path == "" ? 0 : 1

  metadata {
    name = "homelab-backups"
    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
    }
  }

  spec {
    storage_class_name               = "homelab-backups"
    access_modes                     = ["ReadWriteOnce"]
    persistent_volume_reclaim_policy = "Retain"
    capacity = {
      storage = "10Gi"
    }
    claim_ref {
      namespace = "mlops"
      name      = "mlflow-backups"
    }
    persistent_volume_source {
      host_path {
        path = var.backup_node_path
        type = "Directory"
      }
    }
  }
}
