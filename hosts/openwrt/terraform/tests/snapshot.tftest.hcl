mock_provider "openwrt" {}

variables {
  # Test-only passphrase; tofu test keeps state in memory.
  state_passphrase = "test-only-passphrase-not-a-secret-000"
  adopt_existing   = false
  secret_files = {
    "wireless.default_radio0" = { key = "/run/secrets/openwrt/wifi-2g" }
    "wireless.default_radio1" = { key = "/run/secrets/openwrt/wifi-5g" }
    "wireless.wifinet2"       = { key = "/run/secrets/openwrt/wifi-homelab" }
  }
}

run "current_configuration" {
  command = plan

  assert {
    condition     = output.coverage.managed == 101
    error_message = "Every captured section except 42 external DNS records and bootloader metadata must be represented."
  }
  assert {
    condition = alltrue([
      for resource_key, section in local.managed : alltrue([
        for option, value in section.options :
        contains(lookup(local.reference_keys, resource_key, []), option) ? true : openwrt_uci_section.router[resource_key].options[option] == value
        ]) && alltrue([
        for option, value in section.lists : openwrt_uci_section.router[resource_key].lists[option] == tolist(value)
      ])
    ])
    error_message = "Every captured managed scalar and list must survive the Terraform expansion unchanged."
  }
  assert {
    condition     = openwrt_uci_section.router["network.lan"].options.device == "br-lan.99"
    error_message = "Management LAN must remain on VLAN 99."
  }
  assert {
    condition     = openwrt_uci_section.router["network.tf_bridge_vlan_0"].lists.ports == tolist(["lan2:t"])
    error_message = "VLAN 30 must retain its tagged uplink."
  }
  assert {
    condition     = openwrt_uci_section.router["network.tf_bridge_vlan_1"].lists.ports == tolist(["lan1:u*"])
    error_message = "VLAN 99 must retain its untagged/PVID LAN1 port."
  }
  assert {
    condition     = openwrt_uci_section.router["wireless.radio0"].options.htmode == "HT20" && openwrt_uci_section.router["wireless.radio1"].options.htmode == "HE80"
    error_message = "Preserve the measured Wi-Fi settings."
  }
  assert {
    condition     = length(openwrt_uci_order.router["firewall"].sections) == 38
    error_message = "Preserve all firewall sections in their captured order."
  }
  assert {
    condition     = openwrt_uci_section.router["sqm.eth1"].options.interface == "@wan" && openwrt_uci_section.router["sqm.eth1"].options.download == "110000"
    error_message = "Snapshot adoption must not silently repair SQM."
  }
}

run "explicit_dns_takeover" {
  command = plan
  variables {
    manage_dynamic_dns = true
  }
  assert {
    condition     = output.coverage.managed == 143
    error_message = "Explicit DNS takeover must include every captured domain record."
  }
}

run "missing_secrets_are_blocked" {
  command = plan
  variables {
    secret_files = {}
  }
  expect_failures = [
    openwrt_uci_section.router["wireless.default_radio0"],
    openwrt_uci_section.router["wireless.default_radio1"],
    openwrt_uci_section.router["wireless.wifinet2"],
  ]
}

run "plain_lan_http_is_blocked" {
  command = plan
  variables {
    endpoint = "http://192.0.2.1"
  }
  expect_failures = [var.endpoint]
}
