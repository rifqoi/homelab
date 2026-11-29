output "coverage" {
  description = "Captured configuration versus intentionally external ownership."
  value = {
    captured_at      = local.snapshot.captured_at
    captured         = { for config, sections in local.snapshot.configs : config => length(sections) }
    managed          = length(local.managed)
    dynamic_dns      = var.manage_dynamic_dns ? "terraform" : "Atlas and Kubernetes external-dns"
    bootloader       = "captured only; never managed"
    package_versions = local.snapshot.packages
  }
}

output "required_secret_files" {
  description = "Only option names are exposed, never Wi-Fi key values."
  value = {
    for key, section in local.managed : key => section.redacted_options
    if length(section.redacted_options) > 0
  }
}
