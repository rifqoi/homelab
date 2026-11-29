#!/usr/bin/env bash
# Staged adoption helper. Usage (repo root):
#   stage.sh plan  <targets-file> <plan-file>   encrypted saved plan + summary
#   stage.sh apply <plan-file>                  apply exactly that reviewed plan
#   stage.sh verify <targets-file>              re-plan the stage; must be no-op
set -euo pipefail
tf=hosts/openwrt/terraform/scripts/tf.py
targets() { sed 's/^/-target=/' "$1"; }
case "${1:-}" in
  plan)
    mapfile -t t < <(targets "$2")
    "$tf" plan -input=false -no-color -parallelism=1 "${t[@]}" -out="$3" >"$3.log" 2>&1 || {
      echo "PLAN FAILED"; grep -E '^(Error|│)' -A3 "$3.log" | head -n 30; exit 1; }
    grep -E '^Plan:|No changes' "$3.log"
    grep -cE 'will be destroyed|must be replaced' "$3.log" | sed 's/^/destroy\/replace count: /'
    ;;
  apply)
    "$tf" apply -input=false -no-color -parallelism=1 "$2" >"$2.apply.log" 2>&1 || {
      echo "APPLY FAILED"; grep -E '^(Error|│)' -A4 "$2.apply.log" | head -n 40; exit 1; }
    grep -E '^Apply complete' "$2.apply.log"
    ;;
  verify)
    mapfile -t t < <(targets "$2")
    rc=0
    "$tf" plan -input=false -no-color -detailed-exitcode -parallelism=1 "${t[@]}" >"$2.verify.log" 2>&1 || rc=$?
    case $rc in
      0) echo "re-plan: no changes (stage converged)";;
      2) echo "re-plan: CHANGES PENDING"; grep -E '^Plan:|will be' "$2.verify.log" | head -n 20; exit 2;;
      *) echo "re-plan FAILED"; grep -E '^(Error|│)' -A3 "$2.verify.log" | head -n 20; exit 1;;
    esac
    ;;
  *) echo "usage: stage.sh plan|apply|verify ..." >&2; exit 2;;
esac
