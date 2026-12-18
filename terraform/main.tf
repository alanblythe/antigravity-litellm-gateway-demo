resource "random_password" "gateway_api_key" {
  count   = var.gateway_api_key == "" ? 1 : 0
  length  = 32
  special = false
}

locals {
  is_ssh_enclave  = var.deployment_mode == "ssh_enclave"
  gateway_api_key = var.gateway_api_key != "" ? var.gateway_api_key : "sk-agy-${random_password.gateway_api_key[0].result}"
  litellm_bind    = local.is_ssh_enclave ? "127.0.0.1" : "0.0.0.0"
  vm_internal_ip  = google_compute_instance.gateway.network_interface[0].network_ip
  network_tag     = "${var.vm_name}-tag"

  squid_conf = join("\n", concat(
    [
      "http_port ${local.litellm_bind}:3128",
      "access_log stdio:/var/log/squid/access.log",
      "cache deny all",
      "acl SSL_ports port 443",
      "acl CONNECT method CONNECT",
      "http_access deny CONNECT !SSL_ports",
    ],
    [for d in var.blocked_egress_domains : "acl blocked_domains dstdomain ${d}"],
    length(var.blocked_egress_domains) > 0 ? ["http_access deny blocked_domains"] : [],
    [for d in var.allowed_egress_domains : "acl allowed_domains dstdomain ${d}"],
    length(var.allowed_egress_domains) > 0
    ? ["http_access allow allowed_domains", "http_access deny all"]
    : ["http_access allow all"],
    [""]
  ))

  vm_proxy_block = var.enable_egress_proxy ? {
    proxy = {
      address = "http://127.0.0.1:3128"
    }
  } : {}

  workstation_proxy_block = var.enable_egress_proxy && !local.is_ssh_enclave ? {
    proxy = {
      address = "http://${local.vm_internal_ip}:3128"
    }
  } : {}

  litellm_config_yaml = yamlencode({
    model_list = [
      for m in var.models : {
        model_name = m.model_id
        litellm_params = {
          model           = m.vertex_model
          vertex_project  = "os.environ/VERTEX_PROJECT"
          vertex_location = m.vertex_location
          timeout         = 180
        }
      }
    ]
    litellm_settings = {
      drop_params = true
    }
    general_settings = {
      master_key = "os.environ/LITELLM_MASTER_KEY"
    }
  })

  governance_blocks = {
    agentControls = {
      permissionPreset       = var.permission_preset
      remotePermissionPreset = "auto"
    }
    browserControls = {
      browserEnabled = !var.disable_browser
    }
    featureControls = {
      remoteControlEnabled = !var.disable_remote_control
      remoteAgentsEnabled  = !var.disable_remote_agents
    }
  }

  model_catalog = {
    defaultModelId = var.models[0].model_id
    list = [
      for m in var.models : merge(
        {
          modelId     = m.model_id
          displayName = m.display_name
          provider    = "google"
        },
        m.supports_thinking ? { supportsThinking = true } : {}
      )
    ]
  }

  # Remote VM /etc/antigravity/admin_settings.json (used in ssh_enclave mode)
  remote_vm_admin_settings = merge(
    {
      gateway = {
        enabled       = true
        url           = "http://127.0.0.1:4000"
        apiKey        = local.gateway_api_key
        wireProtocol  = "openai"
        routeWebFetch = var.route_web_fetch
        customHeaders = {
          "X-Cost-Center" = var.cost_center_header
        }
      }
      models = local.model_catalog
    },
    local.vm_proxy_block,
    local.governance_blocks
  )

  # Workstation admin_settings.json (encoded as JSON string so both conditional branches share type string):
  # - ssh_enclave: blocks local inference via unreachable loopback + disableConsumerLogin while keeping Remote-SSH usable
  # - standard_gateway: points workstation directly at the VM's LiteLLM endpoint
  workstation_admin_settings_json = local.is_ssh_enclave ? jsonencode({
    authControls = {
      disableConsumerLogin = true
    }
    gateway = {
      enabled      = true
      url          = "http://127.0.0.1:1"
      apiKey       = "blocked-local-workstation"
      wireProtocol = "openai"
    }
    models = {
      defaultModelId = var.models[0].model_id
      list = [
        for m in var.models : merge(
          {
            modelId     = m.model_id
            displayName = "${m.model_id} (Local Blocked)"
            provider    = "google"
          },
          m.supports_thinking ? { supportsThinking = true } : {}
        )
      ]
    }
    }) : jsonencode(merge(
    {
      authControls = {
        disableConsumerLogin = true
      }
      gateway = {
        enabled       = true
        url           = "http://${local.vm_internal_ip}:4000"
        apiKey        = local.gateway_api_key
        wireProtocol  = "openai"
        routeWebFetch = var.route_web_fetch
        customHeaders = {
          "X-Cost-Center" = var.cost_center_header
        }
      }
      models = local.model_catalog
    },
    local.workstation_proxy_block,
    local.governance_blocks
  ))
}

resource "google_service_account" "gateway_vm" {
  account_id   = substr("${replace(var.vm_name, "_", "-")}-sa", 0, 30)
  display_name = "Antigravity LiteLLM Gateway VM Service Account"
}

resource "google_project_iam_member" "vertex_ai_user" {
  project = var.project_id
  role    = "roles/aiplatform.user"
  member  = "serviceAccount:${google_service_account.gateway_vm.email}"
}

resource "google_project_iam_member" "log_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.gateway_vm.email}"
}

resource "google_project_iam_member" "metric_writer" {
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.gateway_vm.email}"
}

resource "google_compute_firewall" "allow_iap_ssh" {
  name    = "${var.vm_name}-allow-iap-ssh"
  network = var.network

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = ["35.235.240.0/20"]
  target_tags   = [local.network_tag]
}

resource "google_compute_firewall" "allow_standard_gateway" {
  count   = local.is_ssh_enclave ? 0 : 1
  name    = "${var.vm_name}-allow-litellm-4000"
  network = var.network

  allow {
    protocol = "tcp"
    ports    = var.enable_egress_proxy ? ["4000", "3128"] : ["4000"]
  }

  source_ranges = var.allowed_gateway_cidrs
  target_tags   = [local.network_tag]
}

resource "google_compute_instance" "gateway" {
  name         = var.vm_name
  machine_type = var.machine_type
  zone         = var.zone
  tags         = [local.network_tag]

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = 50
      type  = "pd-balanced"
    }
  }

  network_interface {
    network    = var.network
    subnetwork = var.subnetwork

    dynamic "access_config" {
      for_each = var.assign_external_ip ? [1] : []
      content {}
    }
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  service_account {
    email  = google_service_account.gateway_vm.email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  metadata_startup_script = templatefile("${path.module}/templates/startup.sh.tftpl", {
    project_id            = var.project_id
    litellm_image         = var.litellm_image
    litellm_bind          = local.litellm_bind
    gateway_api_key       = local.gateway_api_key
    litellm_config_b64    = base64encode(local.litellm_config_yaml)
    install_vm_mdm        = local.is_ssh_enclave
    vm_admin_settings_b64 = base64encode(jsonencode(local.remote_vm_admin_settings))
    enable_egress_proxy   = var.enable_egress_proxy
    squid_image           = var.squid_image
    squid_conf_b64        = base64encode(local.squid_conf)
  })

  depends_on = [
    google_project_iam_member.vertex_ai_user,
    google_project_iam_member.log_writer,
    google_project_iam_member.metric_writer,
  ]
}

resource "local_sensitive_file" "workstation_admin_settings" {
  filename        = "${path.module}/generated/workstation_admin_settings.json"
  content         = "${local.workstation_admin_settings_json}\n"
  file_permission = "0600"
}

resource "local_file" "install_workstation_mdm" {
  filename        = "${path.module}/generated/install_workstation_mdm.sh"
  file_permission = "0755"
  content = templatefile("${path.module}/templates/install_workstation_mdm.sh.tftpl", {
    deployment_mode = var.deployment_mode
    settings_path   = "${path.module}/generated/workstation_admin_settings.json"
  })
}

resource "local_file" "restore_workstation_mdm" {
  filename        = "${path.module}/generated/restore_workstation_mdm.sh"
  file_permission = "0755"
  content         = file("${path.module}/templates/restore_workstation_mdm.sh.tftpl")
}

resource "local_file" "ssh_config_snippet" {
  filename        = "${path.module}/generated/ssh_config_snippet"
  file_permission = "0644"
  content         = <<-EOT
    Host ${var.vm_name}
      HostName ${var.vm_name}
      ProxyCommand gcloud compute start-iap-tunnel %h %p --listen-on-stdin --project=${var.project_id} --zone=${var.zone}
      ServerAliveInterval 30
  EOT
}
