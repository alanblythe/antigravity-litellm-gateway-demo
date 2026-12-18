variable "project_id" {
  description = "Google Cloud project ID hosting Vertex AI and the LiteLLM gateway VM."
  type        = string
}

variable "region" {
  description = "Google Cloud region for networking and regional resources."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Google Cloud zone for the GCE LiteLLM gateway / SSH enclave VM."
  type        = string
  default     = "us-central1-a"
}

variable "deployment_mode" {
  description = "Deployment mode: 'ssh_enclave' (private VM with loopback LiteLLM + locked local workstation MDM forcing Remote-SSH) or 'standard_gateway' (workstations connect directly to LiteLLM on the VM)."
  type        = string
  default     = "ssh_enclave"

  validation {
    condition     = contains(["ssh_enclave", "standard_gateway"], var.deployment_mode)
    error_message = "deployment_mode must be either \"ssh_enclave\" or \"standard_gateway\"."
  }
}

variable "vm_name" {
  description = "Name of the GCE Linux VM."
  type        = string
  default     = "antigravity-gateway-vm"
}

variable "machine_type" {
  description = "GCE machine type for the LiteLLM / SSH enclave VM."
  type        = string
  default     = "e2-standard-4"
}

variable "network" {
  description = "VPC network name."
  type        = string
  default     = "default"
}

variable "subnetwork" {
  description = "Optional subnetwork name (leave null to use the default subnet for the VPC/region)."
  type        = string
  default     = null
}

variable "assign_external_ip" {
  description = "Whether to assign an ephemeral external IP to the VM (false recommended for ssh_enclave with Cloud NAT / Private Google Access)."
  type        = bool
  default     = false
}

variable "allowed_gateway_cidrs" {
  description = "Source CIDR ranges permitted to reach port 4000 when deployment_mode = \"standard_gateway\". Ignored in ssh_enclave mode (where LiteLLM binds strictly to 127.0.0.1:4000)."
  type        = list(string)
  default     = ["10.0.0.0/8"]
}

variable "litellm_image" {
  description = "Pinned LiteLLM container image."
  type        = string
  default     = "ghcr.io/berriai/litellm-database:v1.108.9"
}

variable "gateway_api_key" {
  description = "Optional static API key for LiteLLM. If empty, Terraform generates a random 32-character key."
  type        = string
  default     = ""
  sensitive   = true
}

variable "cost_center_header" {
  description = "Custom X-Cost-Center header sent by Antigravity to LiteLLM."
  type        = string
  default     = "Enterprise-Gateway-Demo"
}

variable "permission_preset" {
  description = "Maximum MDM agentControls.permissionPreset ceiling ('request_review', 'default', 'auto', or 'turbo'). Note: in Enterprise Gateway mode, ceilings below 'turbo' currently disable Auto mode and enforce review/sandbox prompts, blocking Turbo."
  type        = string
  default     = "default"

  validation {
    condition     = contains(["request_review", "default", "auto", "turbo"], var.permission_preset)
    error_message = "permission_preset must be one of: request_review, default, auto, turbo."
  }
}

variable "disable_browser" {
  description = "When true, sets browserControls.browserEnabled = false in MDM admin_settings.json."
  type        = bool
  default     = true
}

variable "disable_remote_control" {
  description = "When true, sets featureControls.remoteControlEnabled = false in MDM admin_settings.json."
  type        = bool
  default     = true
}

variable "disable_remote_agents" {
  description = "When true, sets featureControls.remoteAgentsEnabled = false in MDM admin_settings.json."
  type        = bool
  default     = true
}

variable "route_web_fetch" {
  description = "When true, sets gateway.routeWebFetch = true (removes direct web-fetch egress around the gateway when no forward proxy is set)."
  type        = bool
  default     = true
}

variable "enable_egress_proxy" {
  description = "When true, runs a lightweight Squid explicit forward proxy container on port 3128 (zero TLS MITM / zero custom CA) to block auto-updater domains and optionally enforce an egress domain allowlist."
  type        = bool
  default     = false
}

variable "squid_image" {
  description = "Container image for the optional Squid forward proxy."
  type        = string
  default     = "ubuntu/squid:6.10-24.10_beta"
}

variable "blocked_egress_domains" {
  description = "Domains denied by the Squid forward proxy at the HTTPS CONNECT layer when enable_egress_proxy = true."
  type        = list(string)
  default = [
    "antigravity-hub-auto-updater-974169037036.us-central1.run.app",
    "antigravity-cli-auto-updater-974169037036.us-central1.run.app",
  ]
}

variable "allowed_egress_domains" {
  description = "Optional strict allowlist of destination domains for the Squid forward proxy. When empty (default), Squid operates in denylist mode (blocking blocked_egress_domains and allowing other egress). When non-empty, only listed domains are permitted."
  type        = list(string)
  default     = []
}

variable "models" {
  description = "Approved Vertex AI model fleet exposed through LiteLLM and MDM admin_settings.json."
  type = list(object({
    model_id          = string
    display_name      = string
    vertex_model      = string
    vertex_location   = string
    supports_thinking = optional(bool, false)
  }))
  default = [
    {
      model_id          = "gemini-4-neon"
      display_name      = "Gemini 4 Neon (LiteLLM Gateway)"
      vertex_model      = "vertex_ai/gemini-4-neon"
      vertex_location   = "global"
      supports_thinking = true
    },
    {
      model_id          = "gemini-4-carbon"
      display_name      = "Gemini 4 Carbon (LiteLLM Gateway)"
      vertex_model      = "vertex_ai/gemini-4-carbon"
      vertex_location   = "global"
      supports_thinking = true
    },
    {
      model_id          = "gemini-4-hydrogen"
      display_name      = "Gemini 4 Hydrogen (LiteLLM Gateway)"
      vertex_model      = "vertex_ai/gemini-4-hydrogen"
      vertex_location   = "global"
      supports_thinking = false
    }
  ]
}
