variable "k8s_api_server_ip" {
  description = "ip address of k8s api server"
  type = string
}

variable "master_node_ip" {
  description = "ip address of master node"
  type = string
}

variable "worker_one_node_ip" {
  description = "ip address of worker node"
  type = string
}

variable "worker_two_node_ip" {
  description = "ip address of worker node"
  type = string
}

variable "network_gateway" {
  description = "ip address of proxmox network gateway"
  type = string
}

variable proxmox_ssh_private_key {
  description = "SSH private key for the Proxmox node: PEM contents, or a path to the key file"
  type        = string
  sensitive   = true

  validation {
    condition     = trimspace(var.proxmox_ssh_private_key) != ""
    error_message = "proxmox_ssh_private_key is empty. Is the Bitwarden vault locked? export BW_SESSION=\"$(bw unlock --raw)\" && direnv reload"
  }
}

variable "graylog_ip" {
  type = string
}
