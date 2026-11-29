# OpenTofu-only (hence .tofu): Terraform tooling does not know this block.
# Client-side encryption, so Garage only ever stores ciphertext. SSE-C was
# tested and does not work through Garage/nginx (state stayed readable).
# enforced = true refuses to write unencrypted state or plan files.
terraform {
  encryption {
    key_provider "pbkdf2" "state" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
    }
    state {
      method   = method.aes_gcm.state
      enforced = true
    }
    plan {
      method   = method.aes_gcm.state
      enforced = true
    }
  }
}
