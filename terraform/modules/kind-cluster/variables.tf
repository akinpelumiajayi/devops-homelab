variable "name" {
  description = "Cluster name"
  type        = string
}

variable "node_image" {
  description = "kindest/node image, pinned by digest"
  type        = string
}

variable "worker_count" {
  description = "Number of worker nodes"
  type        = number
}

variable "http_port" {
  description = "Host port mapped to container port 80 on the control-plane node"
  type        = number
  default     = 80
}

variable "https_port" {
  description = "Host port mapped to container port 443 on the control-plane node"
  type        = number
  default     = 443
}
