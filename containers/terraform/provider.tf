locals {
  proxmox_ssh_pem = startswith(trimspace(var.proxmox_ssh_private_key), "-----BEGIN") ? trimspace(var.proxmox_ssh_private_key) : file(var.proxmox_ssh_private_key)
  proxmox_ssh_pub = startswith(trimspace(var.proxmox_ssh_public_key), "ssh-") ? trimspace(var.proxmox_ssh_public_key) : file(var.proxmox_ssh_public_key)
}

provider "proxmox" {
  ssh {
    agent       = false
    private_key = local.proxmox_ssh_pem
  }
}
