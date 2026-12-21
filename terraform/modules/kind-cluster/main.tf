terraform {
  required_version = ">= 1.6.0"

  required_providers {
    kind = {
      source  = "tehcyx/kind"
      version = "~> 0.13"
    }
  }
}

resource "kind_cluster" "this" {
  name            = var.name
  node_image      = var.node_image
  wait_for_ready  = true
  kubeconfig_path = pathexpand("~/.kube/${var.name}.yaml")

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    # Control plane carries the ingress label and maps ports 80/443 to the host,
    # so https://*.localtest.me reaches the Gateway's Envoy proxy with no extra DNS or LB.
    node {
      role = "control-plane"
      kubeadm_config_patches = [
        <<-EOT
        kind: InitConfiguration
        nodeRegistration:
          kubeletExtraArgs:
            node-labels: "ingress-ready=true"
        EOT
      ]
      extra_port_mappings {
        container_port = 80
        host_port      = var.http_port
        protocol       = "TCP"
      }
      extra_port_mappings {
        container_port = 443
        host_port      = var.https_port
        protocol       = "TCP"
      }
      extra_mounts {
        host_path      = var.backup_dir
        container_path = "/var/lib/homelab-backups"
      }
    }

    dynamic "node" {
      for_each = range(var.worker_count)
      content {
        role = "worker"
        # Every node mounts the backup folder: the backup Job runs on whichever node holds
        # MLflow's volume.
        extra_mounts {
          host_path      = var.backup_dir
          container_path = "/var/lib/homelab-backups"
        }
        labels = {
          "homelab/pool" = "general"
        }
      }
    }
  }
}
