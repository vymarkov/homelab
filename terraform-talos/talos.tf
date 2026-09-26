resource "talos_machine_secrets" "this" {
  talos_version = local.talos_version_tag
}

data "talos_client_configuration" "this" {
  cluster_name         = var.cluster_name
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoints            = local.controlplane_ips
  nodes                = local.all_node_ips
}

data "talos_machine_configuration" "controlplane" {
  for_each = var.controlplane_nodes

  cluster_name       = var.cluster_name
  machine_type       = "controlplane"
  cluster_endpoint   = local.cluster_endpoint
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = local.talos_version_tag
  kubernetes_version = var.kubernetes_version != "" ? var.kubernetes_version : null

  # Talos 1.12+: hostname lives in HostnameConfig, not machine.network.hostname
  # (setting both → "static hostname is already set in v1alpha1 config").
  # auto: off is required when setting a static hostname (conflicts with auto: stable).
  config_patches = [
    yamlencode({
      machine = {
        network = {
          nameservers = var.dns_servers
        }
        install = {
          disk  = var.talos_install_disk
          image = local.install_image
        }
      }
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "HostnameConfig"
      auto       = "off"
      hostname   = each.key
    }),
    # Own CoreDNS (ts.net → Tailscale DNSConfig nameserver). See coredns.tf.
    yamlencode(local.coredns_cluster_patch),
  ]
}

data "talos_machine_configuration" "worker" {
  for_each = var.worker_nodes

  cluster_name       = var.cluster_name
  machine_type       = "worker"
  cluster_endpoint   = local.cluster_endpoint
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = local.talos_version_tag
  kubernetes_version = var.kubernetes_version != "" ? var.kubernetes_version : null

  config_patches = [
    yamlencode({
      machine = {
        network = {
          nameservers = var.dns_servers
        }
        install = {
          disk  = var.talos_install_disk
          image = local.install_image
        }
      }
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "HostnameConfig"
      auto       = "off"
      hostname   = each.key
    }),
  ]
}

# Give VMs time to boot the ISO into Talos maintenance mode with nocloud networking.
resource "time_sleep" "wait_for_talos_api" {
  depends_on = [proxmox_virtual_environment_vm.talos]

  create_duration = var.talos_config_delay
}

resource "talos_machine_configuration_apply" "controlplane" {
  for_each = var.controlplane_nodes

  depends_on = [time_sleep.wait_for_talos_api]

  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.controlplane[each.key].machine_configuration
  node                        = each.value.ip
  endpoint                    = each.value.ip

  timeouts = {
    create = "10m"
  }
}

resource "talos_machine_configuration_apply" "worker" {
  for_each = var.worker_nodes

  depends_on = [time_sleep.wait_for_talos_api]

  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.worker[each.key].machine_configuration
  node                        = each.value.ip
  endpoint                    = each.value.ip

  timeouts = {
    create = "10m"
  }
}

resource "talos_machine_bootstrap" "this" {
  depends_on = [
    talos_machine_configuration_apply.controlplane,
    talos_machine_configuration_apply.worker,
  ]

  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = local.first_controlplane_ip
  endpoint             = local.first_controlplane_ip

  timeouts = {
    create = "10m"
  }
}

resource "talos_cluster_kubeconfig" "this" {
  depends_on = [talos_machine_bootstrap.this]

  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = local.first_controlplane_ip
  endpoint             = local.first_controlplane_ip

  timeouts = {
    create = "10m"
  }
}

resource "local_sensitive_file" "kubeconfig" {
  content         = talos_cluster_kubeconfig.this.kubeconfig_raw
  filename        = var.write_kubeconfig_path
  file_permission = "0600"
}

resource "local_sensitive_file" "talosconfig" {
  content         = data.talos_client_configuration.this.talos_config
  filename        = var.write_talosconfig_path
  file_permission = "0600"
}
