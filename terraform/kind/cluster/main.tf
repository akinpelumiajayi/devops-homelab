# Stage 1 of 2 for the kind lab: the cluster, and nothing that runs inside it.
#
# The platform (stage 2, ../platform) is a separate root with its own state. It reads
# this stage's outputs, so its Kubernetes and Helm providers always get the address of a
# cluster that already exists. With both stages in one root, replacing the cluster left
# that address unknown at plan time and the providers fell back to localhost.

module "cluster" {
  source = "../../modules/kind-cluster"

  name         = var.cluster_name
  node_image   = var.node_image
  worker_count = var.worker_count
  http_port    = var.http_port
  https_port   = var.https_port
  backup_dir   = pathexpand(var.backup_dir)
}
