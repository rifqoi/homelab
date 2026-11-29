terraform {
  # State lives in Garage on atlas. Garage credentials and the encryption
  # passphrase come from SOPS via scripts/tf.py, never from this file or from
  # .terraform/, so nothing secret is persisted locally.
  backend "s3" {
    bucket = "terraform-bucket"
    key    = "openwrt/q20.tfstate"
    region = "garage"

    endpoints = {
      s3 = "https://s3.garage.rifqoi.com"
    }
    use_path_style              = true
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true

    # Atlas reaches Garage through the router (br30 -> 192.168.30.1 -> VLAN 31),
    # so a network reload during apply can briefly break state uploads.
    # Extra retries ride out that blip instead of failing the save.
    max_retries = 25

    # Garage 2.5 ignores If-None-Match on PUT (scripts/check-garage-lock.sh
    # fails), so a lockfile would not stop concurrent runs. scripts/tf.py
    # serialises runs on one machine; never run it from two machines at once.
    use_lockfile = false
  }

  # State is encrypted client-side by OpenTofu: see encryption.tofu.
}
