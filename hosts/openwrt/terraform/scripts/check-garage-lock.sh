#!/usr/bin/env bash
# Verify Garage rejects a second conditional PUT (If-None-Match: *), which
# Terraform's use_lockfile relies on. Writes and deletes one test object.
# Expects AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY in the environment, e.g.
#   sops exec-env secrets/openwrt-terraform.yaml 'AWS_ACCESS_KEY_ID=$garage_access_key_id \
#     AWS_SECRET_ACCESS_KEY=$garage_secret_access_key bash hosts/openwrt/terraform/scripts/check-garage-lock.sh'
set -euo pipefail
: "${AWS_ACCESS_KEY_ID:?missing}" "${AWS_SECRET_ACCESS_KEY:?missing}"
url="https://s3.garage.rifqoi.com/terraform-bucket/openwrt/.lock-check-$$"
s3() { curl -sS -o /dev/null -w '%{http_code}' --aws-sigv4 "aws:amz:garage:s3" \
  --user "$AWS_ACCESS_KEY_ID:$AWS_SECRET_ACCESS_KEY" "$@"; }
trap 's3 -X DELETE "$url" >/dev/null || true' EXIT
first=$(s3 -X PUT -H 'If-None-Match: *' --data-binary first "$url")
second=$(s3 -X PUT -H 'If-None-Match: *' --data-binary second "$url")
echo "first conditional PUT: $first (want 200); second: $second (want 412)"
[ "$first" = 200 ] && [ "$second" = 412 ] && echo "OK: Garage enforces state locking" && exit 0
echo "FAIL: locking is not enforced; do not rely on use_lockfile" >&2
exit 1
