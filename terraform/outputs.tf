output "deployment_mode" {
  description = "Active deployment mode (ssh_enclave or standard_gateway)."
  value       = var.deployment_mode
}

output "vm_name" {
  description = "Provisioned GCE VM name."
  value       = google_compute_instance.gateway.name
}

output "vm_internal_ip" {
  description = "Internal VPC IP address of the LiteLLM gateway VM."
  value       = local.vm_internal_ip
}

output "gateway_api_key" {
  description = "LiteLLM gateway API key (sensitive)."
  value       = local.gateway_api_key
  sensitive   = true
}

output "workstation_admin_settings_path" {
  description = "Path to the generated workstation admin_settings.json file."
  value       = local_sensitive_file.workstation_admin_settings.filename
}

output "install_script_path" {
  description = "Path to the generated workstation MDM install script."
  value       = local_file.install_workstation_mdm.filename
}

output "restore_script_path" {
  description = "Path to the generated workstation MDM restore script."
  value       = local_file.restore_workstation_mdm.filename
}

output "ssh_config_snippet_path" {
  description = "Path to the generated ~/.ssh/config IAP snippet."
  value       = local_file.ssh_config_snippet.filename
}

output "next_steps" {
  description = "Commands to configure your workstation after terraform apply."
  value       = <<-EOT
    1. Append the IAP SSH entry to ~/.ssh/config:
       cat ${local_file.ssh_config_snippet.filename} >> ~/.ssh/config
    2. Install workstation MDM admin_settings.json (deployment_mode = ${var.deployment_mode}):
       bash ${local_file.install_workstation_mdm.filename}
    3. Restart Antigravity Desktop App (or CLI).
       To revert workstation MDM later:
       bash ${local_file.restore_workstation_mdm.filename}
  EOT
}
