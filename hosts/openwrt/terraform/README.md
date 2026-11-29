# Q20 current-state Terraform

This is a sanitized declaration of the live JCG Q20 captured on 2026-11-29,
not a new network design and not a complete disaster-recovery backup. Terraform
has not been applied to the router. Do not run the old Dewclaw configuration:
`../configuration.nix` is historical and omits the live VLANs.

## Coverage and ownership

`snapshot.json` is the editable source of truth for UCI values. It captures all
144 sections in all 14 `/etc/config` packages, preserving scalar versus list
options, list order, section order, anonymous selectors, and explicitly named
sections. `main.tf` expands these into generic `openwrt_uci_section` resources;
this avoids dropping settings unsupported by a typed resource.

| Area | Captured behavior |
| --- | --- |
| Network | bridge `br-lan`, WAN DHCP/DHCPv6, loopback, ULA, packet steering, Tailscale device |
| VLANs | 30/31/40 tagged on LAN2; VLAN 99 untagged/PVID on LAN1 |
| Interfaces | LAN `192.168.11.1/24` on `br-lan.99`; homelab `.30.1`, VMs `.31.1`, IoT `.40.1` |
| Firewall | all 38 sections: defaults, 6 zones, 11 forwardings, 20 rules; exact order retained |
| DHCP/DNS | all pools, Atlas reservation, upstream DNS and dnsmasq options; 42 domain records captured |
| Wireless | radio0 ID/channel 11/HT20; radio1 ID/channel 36/HE80; all 3 SSIDs, bindings and flags |
| Services | Dropbear, rpcd, LuCI, uhttpd, system/NTP, ucitrack, metrics exporter, SQM, Tailscale UCI |
| Inventory | installed package versions, enabled init symlinks, and `sysupgrade -l` file paths |

By default 101 UCI sections are managed. Two explicit exceptions:

- `dhcp` sections of type `domain` remain **captured but unmanaged**, because
  `modules/container/container.nix` and the Kubernetes external-dns webhook
  write them. Set `manage_dynamic_dns = true` only after retiring both writers;
  doing so raises managed coverage to 143 sections. Terraform does not delete
  unrelated/new sections simply because they are absent from this snapshot.
- `ubootenv` is **captured only**, never applied. Bootloader environment access
  is not part of a network-configuration migration.

`manage_enabled_services` optionally enables captured boot services. It does
not stop/start services, disable others, install packages, or claim to restore
an entire firmware image. Package versions are inventory, not cross-release
version pins. On an upgraded router, install/reconcile the compatible packages
before adopting their UCI configurations. The candidate package resource uses
helpers tested on newer OpenWrt; automated package installation is deliberately
not part of this 23.05 snapshot.

### Files and identities outside UCI

Read-only inspection found the local nftables include
`/etc/nftables.d/10-custom-filter-chains.nft` contains only commented examples,
`/etc/rc.local` is the default no-op, root crontab is empty, `/etc/hosts` is
standard, and sysctl/sysupgrade files contain comments only. No extra active
firewall policy was found in those files. Generated Tailscale firewall rules
are runtime output, not static UCI policy; do not import them as firewall rules.

The snapshot records backup file **paths**, not contents. It does not capture
root passwords/hashes, SSH private or authorized keys, TLS private keys or
certificates, Tailscale identity/state, firmware/calibration/bootloader data,
DHCP leases, or arbitrary files elsewhere in the overlay. Take an encrypted,
verified offline backup before firmware upgrades; this module cannot replace it.
Tailscale must be separately restored or re-enrolled after a rebuild.

## Tooling

From the repository root:

```sh
nix run path:.#openwrt -- init -backend=false
TF_VAR_state_passphrase=validate-only-passphrase-not-a-secret \
  nix run path:.#openwrt -- validate
nix run path:.#openwrt -- fmt -check -recursive
nix run path:.#openwrt -- test
python3 -m unittest discover -s hosts/openwrt/terraform/scripts -p 'test_*.py'
```

The tool is **OpenTofu** (`tofu`), not Terraform: it encrypts state client-side
(see below). The `.tf` files stay Terraform-syntax; the OpenTofu-only
`encryption` block lives in `encryption.tofu` so Terraform tooling such as
`terraform-ls` ignores it instead of flagging it.

The `path:.` form includes newly created, not-yet-tracked files during local
development. After committing, `nix run .#openwrt -- ...` also works. The wrapper
sets a filesystem-only mirror for the pinned provider, then runs OpenTofu in
`hosts/openwrt/terraform`; it does not apply anything implicitly. Override
`OPENWRT_TF_DIR` only when intentionally operating a separate copy.

The provider is **reznakt/openwrt**, source commit
`45b78ddfde6284b4b059ea7d8ac785b2cacf1553`, version 0.1.0. It is not published on
a registry. `flake.lock` pins its source; Nix builds a local provider mirror at
`registry.opentofu.org/reznakt/openwrt`, OpenTofu's native registry address.

Local validation passed on `darwin_arm64` with OpenTofu 1.13.5: the Nix
provider/CLI build, `tofu validate`, all four mocked plan tests, all 13 Python
tests (snapshot fidelity and the `tf.py` secret wrapper), and formatting. The mock coverage test checks every managed scalar
and list against the snapshot, not just resource counts. The dependency lock
currently contains the locally computed `darwin_arm64` provider checksum only;
other platforms need their own built mirror and reviewed lock checksums before
initialization. No live provider plan/import/apply has been run.

One local patch allows hyphens in generic UCI **config filenames**, needed for
`prometheus-node-exporter-lua`. Section-name validation remains unchanged. The
Go vendor hash is explicitly pinned in `flake.nix` because upstream's hash did
not match the dependency output with the repository's pinned build environment.

The provider documents testing on OpenWrt 24.10. Compatibility and rollback on
this Q20's 23.05.5 are **not yet live-validated**. Its generic UCI API is suitable
for representing the snapshot; local validation is not proof of deployment
safety. Source review and mocked plans do not test the router API.

## Secrets and transport

The three Wi-Fi key values are redacted on the router **before SSH transmits
the snapshot**. Never add them to JSON, Nix, tfvars values or the Nix store.

All credentials live in `secrets/openwrt-terraform.yaml` (SOPS, encrypted to
the Mac key and `age_rifqoi`). Run every OpenTofu command through the wrapper
from the repo root, e.g. `hosts/openwrt/terraform/scripts/tf.py plan`. It
defaults `SOPS_AGE_KEY_FILE` to `~/.config/sops/age/keys.txt` and requires
these single-line string fields:

| Field | Used as |
| --- | --- |
| `rpc_password` | router root/rpcd password, via `OPENWRT_PASSWORD_FILE` |
| `wifi_2g_key`, `wifi_5g_key`, `wifi_homelab_key` | existing Wi-Fi keys, via `secret_files` |
| `garage_access_key_id`, `garage_secret_access_key` | Garage S3 key for `terraform-bucket` |
| `state_passphrase` | 32+ chars (`openssl rand -base64 32`); OpenTofu state/plan encryption passphrase |

The four file-backed values are written to a private (0700/0600) directory
at the stable path `$TMPDIR/openwrt-terraform-credentials`, so the paths
recorded in state never drift, and removed when the command exits. A crash can
leave it behind; delete it once no run is active. The Garage key and the
passphrase (`TF_VAR_state_passphrase`) only reach OpenTofu's environment.
Because that directory is created exclusively, a second concurrent `tf.py`
run on the same machine refuses to start. Inherited `TF_*`, `AWS_*`, `SOPS_*`,
`AGE_*` and `OPENWRT_*` variables are dropped so no work profile or CLI
override leaks in. `secrets.auto.tfvars.example` documents the manual
alternative (paths only); the module refuses a plan missing any path.

`rpcd`'s `$p$root` means "use the root account password"; it is a reference,
not the password or hash. Similarly the uhttpd key and LuCI passwd values are
paths, not file contents. These harmless values use write-only provider maps
because its option-name heuristic classifies them as secrets.

Use a separate terminal for the trusted SSH tunnel:

```sh
ssh -N -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=yes \
  -L 127.0.0.1:18880:127.0.0.1:80 root@192.168.11.1
```

The default provider endpoint is `http://127.0.0.1:18880`; its HTTP traffic
travels inside SSH, not plaintext across the LAN. The module rejects non-loopback
HTTP endpoints and never skips TLS verification. It uses the existing root
rpcd login; creating a limited Terraform login/ACL is a separately approved
router change. Do not expose this tunnel publicly.

## State in Garage

`backend.tf` stores state at `s3://terraform-bucket/openwrt/q20.tfstate` on
`https://s3.garage.rifqoi.com` (nginx TLS in front of the `garage-s3`
container), using the dedicated Garage key `openwrt-terraform` with read/write
on `terraform-bucket` only.

**Encryption.** `encryption.tofu` encrypts state and plans client-side
(PBKDF2 key from `state_passphrase`, AES-GCM), and `enforced = true` refuses to
write them unencrypted. Garage only ever stores `encrypted_data`. This was
verified on 2026-11-29 with a probe state: the raw object held no plaintext,
OpenTofu decrypted it with the passphrase and rejected a wrong one. S3 SSE-C
was tried first and does **not** work here: the state stayed readable without
the key. **Losing `state_passphrase` (the SOPS file) makes the state
unrecoverable**; keep the SOPS file backed up. `.terraform/` holds only
non-secret backend settings.

**Locking.** Garage 2.5 ignores `If-None-Match` on PUT
(`scripts/check-garage-lock.sh` fails: second PUT returns 200, not 412), so
`use_lockfile = false`. `tf.py` serialises runs on one machine; **never run it
from two machines at once.** Re-run the check after a Garage upgrade; if it
passes, enable `use_lockfile`.

Encryption matters because import refresh puts the live Wi-Fi keys into
`sensitive_options` before they move to write-only secret files: "sensitive"
only hides output. Never commit a local `terraform.tfstate`, and after adoption
confirm the keys left the state without printing them. Garage keeps no object
versions here unless you enable them.

The Garage key was created on atlas with `garage key create openwrt-terraform`
and `garage bucket allow --read --write terraform-bucket --key
openwrt-terraform` (inside the `garage-s3` container); its ID and secret went
straight into SOPS without being printed. With the SSH tunnel up, run
`scripts/tf.py init` once, then `scripts/tf.py plan`.

## Adoption procedure (not executed)

1. Work over Ethernet with a recovery route to the Q20. Back up the full current
   configuration and identities securely; keep a known-good firmware image.
2. Freeze manual UCI edits. Refresh into a **new** sanitized file, compare it
   with `snapshot.json`, and reconcile drift before planning. Keep the DNS
   writers running only while their records remain unmanaged.
3. Establish the SSH tunnel and run `scripts/tf.py init` (Garage key, state
   passphrase and SOPS fields are already in place).
4. Run an **unsaved** `scripts/tf.py plan` and review imports, changes and
   any provider warnings in a trusted terminal. Avoid provider trace logs.
   The default import blocks adopt existing sections; missing sections cause
   adoption to fail rather than silently assuming a clean router.
5. Do not expect a no-op first plan: 67 anonymous managed sections become stable
   `tf_<type>_<index>` names. Renaming plus per-resource UCI apply/confirm causes
   many separate service reloads. With the configured 10-second holdoff this
   can take over 11 minutes. This is **not one atomic apply**, and provider
   rollback covers a single transaction, not the whole Terraform run.
6. Review/stage package groups with an explicit migration plan. Firewall and
   network ordering resources depend on their sections and restore final
   captured order, but they do not make intermediate changes atomic. Never
   approve deletions/replacements or changed ports, addresses, policies or
   Wi-Fi keys just to get through adoption. `prevent_destroy` blocks resource
   destruction; it does not protect against a bad in-place update.
7. Only after separate approval, apply the reviewed plan in a maintenance
   window, verify connectivity/VLAN isolation/DNS/Wi-Fi and inspect state
   securely. Recapture to verify semantic equivalence after anonymous renaming.
8. Set `adopt_existing = false` after successful adoption: old anonymous
   selectors become invalid when sections are named. Do not repeatedly import
   the old snapshot after editing/reordering sections or upgrading firmware.

For rebuilding an empty device, this is not a turnkey bootstrap: package
availability, identities, default config conflicts, secret provisioning and
cross-resource application order need a separately reviewed procedure.

## Refreshing the snapshot safely

```sh
python3 hosts/openwrt/terraform/scripts/capture.py \
  --output /tmp/q20-review.json
```

The exporter runs only read-only `ubus`, package-list and filesystem operations
over SSH. It redacts credential-looking option names remotely and retains only
three explicit harmless references (root password reference and file paths).
`capture.py` refuses to overwrite an existing output and validates the JSON
before writing. Never refresh directly over the declaration without reviewing
the diff: that would turn accidental live drift into desired configuration.

Current settings are preserved, not fixed: SQM still declares `@wan`, 110/80 Mbps;
WPA/WPA2 mixed mode and existing firewall exceptions remain exactly as captured.
Review remediation separately from state adoption.
