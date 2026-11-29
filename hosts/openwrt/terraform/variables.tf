variable "endpoint" {
  type        = string
  default     = "http://127.0.0.1:18880"
  description = "LuCI ubus endpoint reached through a trusted SSH tunnel; never send the router password over LAN HTTP."

  validation {
    condition     = can(regex("^http://127\\.0\\.0\\.1:[0-9]+$", var.endpoint))
    error_message = "Use an SSH-forwarded loopback endpoint; this module does not disable TLS verification."
  }
}

variable "secret_files" {
  type        = map(map(string))
  default     = {}
  description = "Existing Wi-Fi key files, keyed by resource key then UCI option (e.g. wireless.default_radio0 -> key -> absolute local path). Values are paths, not secrets."

  validation {
    condition = alltrue(flatten([
      for options in values(var.secret_files) : [
        for secret_path in values(options) : startswith(secret_path, "/") && !startswith(secret_path, "/nix/store/") && !startswith(secret_path, "${abspath("${path.module}/../../..")}/")
      ]
    ]))
    error_message = "Secret file paths must be absolute paths outside this repository and the Nix store."
  }
}

variable "adopt_existing" {
  type        = bool
  default     = true
  description = "Import the captured existing sections. Set false only after adoption, or for a separately reviewed rebuild onto an empty device."
}

variable "manage_dynamic_dns" {
  type        = bool
  default     = false
  description = "Adopt captured dhcp.domain entries only after disabling the Atlas/Kubernetes DNS writers. Default leaves their records alone."
}

variable "state_passphrase" {
  type        = string
  sensitive   = true
  description = "Client-side state/plan encryption passphrase, from SOPS via scripts/tf.py (TF_VAR_state_passphrase). Losing it makes the state unreadable."

  validation {
    condition     = length(var.state_passphrase) >= 32
    error_message = "state_passphrase must be at least 32 characters (openssl rand -base64 32)."
  }
}

variable "manage_enabled_services" {
  type        = bool
  default     = false
  description = "Optionally enable the captured init services at boot. Does not force running state or disable other services. Package availability must be checked first."
}
