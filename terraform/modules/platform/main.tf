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
    ingress_nginx  = "4.15.1"
    metrics_server = "3.14.0"
    prometheus     = "94.5.0"
    argocd         = "10.20.4"
    argocd_apps    = "2.0.10"
    argo_rollouts  = "2.43.12"
    loki           = "7.7.0"
    tempo          = "3.2.1"
    alloy          = "1.16.0"
    kyverno        = "3.10.0"
  }
}

# Namespaces are created here, not by Helm, so labels and lifecycle stay in Terraform.
resource "kubernetes_namespace_v1" "this" {
  for_each = toset(["ingress-nginx", "monitoring", "argocd", "argo-rollouts", "kyverno"])

  metadata {
    name = each.key
    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
    }
  }
}

resource "helm_release" "ingress_nginx" {
  name       = "ingress-nginx"
  repository = "https://kubernetes.github.io/ingress-nginx"
  chart      = "ingress-nginx"
  version    = local.charts.ingress_nginx
  namespace  = kubernetes_namespace_v1.this["ingress-nginx"].metadata[0].name
  wait       = true
  timeout    = 600

  values = [file("${path.module}/values/ingress-nginx.yaml")]
}

resource "helm_release" "metrics_server" {
  name       = "metrics-server"
  repository = "https://kubernetes-sigs.github.io/metrics-server"
  chart      = "metrics-server"
  version    = local.charts.metrics_server
  namespace  = "kube-system"

  # kind kubelets use self-signed certs. Real clusters drop this flag.
  set = [{
    name  = "args[0]"
    value = "--kubelet-insecure-tls"
  }]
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

  depends_on = [helm_release.ingress_nginx]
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

  depends_on = [helm_release.ingress_nginx]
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
# ingress-nginx in steps and asks Prometheus whether the new version is healthy.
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
  depends_on = [helm_release.ingress_nginx, helm_release.kube_prometheus_stack]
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

  # The Rollout, AnalysisTemplate and Kyverno policy CRDs must exist before Argo CD syncs.
  depends_on = [helm_release.argocd, helm_release.kube_prometheus_stack, helm_release.argo_rollouts, helm_release.kyverno]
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
