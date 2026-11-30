variable "name" {
  description = "Cluster name"
  type        = string
}

variable "kubernetes_version" {
  description = "kindest/node image tag"
  type        = string
}

variable "worker_count" {
  description = "Number of worker nodes"
  type        = number
}
