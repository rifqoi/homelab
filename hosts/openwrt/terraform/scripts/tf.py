#!/usr/bin/env python3
"""Run OpenTofu for the Q20 with credentials decrypted from SOPS.

Usage: tf.py <tofu arguments>   e.g. tf.py init, tf.py plan, tf.py apply

Router, Wi-Fi, Garage and state-encryption secrets are decrypted in memory.
Only values OpenTofu must read from files are written, to a private
directory at a stable path (so recorded paths do not drift), and removed on
exit. Everything else is passed through the child environment only.
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

FILE_FIELDS = {
    "rpc_password": "rpc-password",
    "wifi_2g_key": "wifi-2g",
    "wifi_5g_key": "wifi-5g",
    "wifi_homelab_key": "wifi-homelab",
}
ENV_FIELDS = {
    "garage_access_key_id": "AWS_ACCESS_KEY_ID",
    "garage_secret_access_key": "AWS_SECRET_ACCESS_KEY",
    "state_passphrase": "TF_VAR_state_passphrase",
}
MIN_PASSPHRASE = 32
FIELDS = (*FILE_FIELDS, *ENV_FIELDS)
CREDENTIAL_DIR = Path(tempfile.gettempdir()).resolve() / "openwrt-terraform-credentials"


def decrypt_credentials(path):
    result = subprocess.run(
        ["sops", "--decrypt", "--output-type", "json", str(path)],
        capture_output=True, text=True, check=False, timeout=60,
    )
    if result.returncode:
        # SOPS stderr describes key-access failures; it never contains plaintext.
        detail = "\n".join(result.stderr.strip().splitlines()[:6])
        raise ValueError(f"SOPS decryption failed (exit {result.returncode}):\n{detail}")
    try:
        data = json.loads(result.stdout)
    except (ValueError, TypeError) as error:
        raise ValueError("SOPS output was not valid JSON") from error
    if not isinstance(data, dict):
        raise ValueError("SOPS document must be a mapping")
    for field in FIELDS:
        value = data.get(field)
        if not isinstance(value, str) or not value or any(c in value for c in "\r\n\0"):
            present = ", ".join(sorted(map(str, data))) or "none"
            raise ValueError(
                f"Missing or invalid field '{field}' (must be a non-empty single-line string). "
                f"Fields present: {present}. Required: {', '.join(FIELDS)}")
    if len(data["state_passphrase"]) < MIN_PASSPHRASE:
        raise ValueError(f"state_passphrase must be at least {MIN_PASSPHRASE} characters (openssl rand -base64 32)")
    return {field: data[field] for field in FIELDS}


def write_credentials(values, directory):
    # Exclusive creation: refuse to reuse a directory another run (or a crash) left behind.
    directory.mkdir(mode=0o700)
    paths = {}
    for field, name in FILE_FIELDS.items():
        path = directory / name
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "w") as target:
            target.write(values[field])
        paths[field] = str(path)
    return paths


def child_environment(values, paths, module, inherited):
    environment = {
        key: value for key, value in inherited.items()
        if not key.startswith(("TF_", "SOPS_", "AGE_", "OPENWRT_", "AWS_"))
    }
    environment.update({env: values[field] for field, env in ENV_FIELDS.items()})
    environment.update({
        "OPENWRT_TF_DIR": str(module),
        "OPENWRT_PASSWORD_FILE": paths["rpc_password"],
        "TF_VAR_secret_files": json.dumps({
            "wireless.default_radio0": {"key": paths["wifi_2g_key"]},
            "wireless.default_radio1": {"key": paths["wifi_5g_key"]},
            "wireless.wifinet2": {"key": paths["wifi_homelab_key"]},
        }),
    })
    return environment


def main(arguments):
    module = Path(__file__).resolve().parents[1]
    repo = module.parents[2]
    if not arguments or arguments[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if arguments else 2
    if CREDENTIAL_DIR.is_relative_to(repo) or CREDENTIAL_DIR.is_relative_to("/nix/store"):
        print("tf.py stopped: credential directory must be outside the repository and Nix store")
        return 1
    secrets = Path(os.environ.get("OPENWRT_SOPS_FILE", repo / "secrets/openwrt-terraform.yaml"))
    os.environ.setdefault("SOPS_AGE_KEY_FILE", str(Path.home() / ".config/sops/age/keys.txt"))
    os.umask(0o077)

    def interrupted(signum, _frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, interrupted)
    created = False
    try:
        values = decrypt_credentials(secrets)
        try:
            paths = write_credentials(values, CREDENTIAL_DIR)
        except FileExistsError:
            print(f"tf.py stopped: {CREDENTIAL_DIR} already exists. Another run is active, "
                  "or a previous run crashed; remove it once no run is active.")
            return 1
        created = True
        environment = child_environment(values, paths, module, os.environ)
        # stdio is inherited so `apply` can prompt; Terraform masks sensitive values itself.
        return subprocess.run(
            ["nix", "run", f"path:{repo}#openwrt", "--", *arguments],
            cwd=repo, env=environment, check=False,
        ).returncode
    except ValueError as error:
        print(f"tf.py stopped: {error}")
        return 1
    except FileNotFoundError as error:
        print(f"tf.py stopped: required file or tool not found: {error.filename}")
        return 1
    except OSError as error:
        print(f"tf.py stopped: {type(error).__name__}: {error.strerror or error}")
        return 1
    except subprocess.TimeoutExpired as error:
        # Never print error.output/stderr: they may hold decrypted payloads.
        print(f"tf.py stopped: '{' '.join(map(str, error.cmd[:3]))}' timed out after {error.timeout}s")
        return 1
    finally:
        if created:
            shutil.rmtree(CREDENTIAL_DIR, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
