terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    openwrt = {
      source  = "registry.opentofu.org/reznakt/openwrt"
      version = "= 0.1.0"
    }
  }
}

provider "openwrt" {
  endpoint      = var.endpoint
  username      = "root"
  rollback      = true
  apply_timeout = 90
  apply_holdoff = 10
  # Credentials come from OPENWRT_PASSWORD_FILE, never the Nix store.
}

locals {
  snapshot = jsondecode(file("${path.module}/snapshot.json"))

  sections = flatten([
    for config, sections in local.snapshot.configs : [
      for s in sections : merge(s, {
        config    = config
        section   = s.anonymous ? "tf_${replace(replace(replace(replace(s.selector, "@", ""), "[", "_"), "]", ""), "-", "_")}" : s.name
        import_id = "${config}.${s.selector}"
      })
    ]
  ])

  managed = {
    for s in local.sections : "${s.config}.${s.section}" => s
    if s.config != "ubootenv" && !(s.config == "dhcp" && s.type == "domain" && !var.manage_dynamic_dns)
  }

  # These are paths/root-account references, not credential values. The
  # provider classifies their option names as sensitive nevertheless.
  reference_keys = {
    "luci.flash_keep" = ["passwd"]
    "uhttpd.main"     = ["key"]
    "rpcd.tf_login_0" = ["password"]
  }

  ordered_configs = {
    for config in ["network", "firewall"] : config => [
      for s in local.sections : "${s.config}.${s.section}" if s.config == config
    ]
  }
}

resource "openwrt_uci_section" "router" {
  for_each = local.managed

  config  = each.value.config
  type    = each.value.type
  section = each.value.section
  options = {
    for key, value in each.value.options : key => value
    if !contains(lookup(local.reference_keys, each.key, []), key)
  }
  lists = length(each.value.lists) == 0 ? null : each.value.lists

  sensitive_options_wo = length(lookup(local.reference_keys, each.key, [])) == 0 ? null : {
    for key in local.reference_keys[each.key] : key => each.value.options[key]
  }
  sensitive_options_files = length(each.value.redacted_options) == 0 ? null : {
    for key in each.value.redacted_options : key => lookup(
      lookup(var.secret_files, each.key, {}), key, "/missing-openwrt-secret/${each.value.section}/${key}"
    )
  }

  lifecycle {
    prevent_destroy = true

    precondition {
      condition = alltrue([
        for key in each.value.redacted_options : contains(keys(lookup(var.secret_files, each.key, {})), key)
      ])
      error_message = "Supply existing secret file paths in secret_files for ${each.key}; never apply with a missing Wi-Fi key."
    }
  }
}

# Import blocks stage adoption in a plan; they do not themselves authorize
# applying that plan. Anonymous sections will be renamed to stable tf_* names.
import {
  for_each = var.adopt_existing ? local.managed : {}
  to       = openwrt_uci_section.router[each.key]
  id       = each.value.import_id
}

resource "openwrt_uci_order" "router" {
  for_each = local.ordered_configs
  config   = each.key
  sections = [for key in each.value : openwrt_uci_section.router[key].section]

  lifecycle {
    prevent_destroy = true
  }
}

# Optional, additive service enablement; do not restart services just to adopt
# the snapshot. Runtime state and Tailscale identity are not recreated here.
resource "openwrt_service" "enabled" {
  for_each = var.manage_enabled_services ? {
    for service in local.snapshot.enabled_services : basename(service.target) => service
  } : {}
  name    = each.key
  enabled = true

  depends_on = [openwrt_uci_section.router]
}
