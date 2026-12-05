#!/bin/bash

# Runs the dev-sec CIS benchmark (https://github.com/dev-sec/cis-dil-benchmark)
# against the build VM from the machine running packer, over packer's SSH
# connection. Nothing is installed in the image.
#
# Writes the full report to logs/cis-<image>.{json,html,log} and prints a one
# line summary. Never fails the build: this is for tracking, not gating.
#
# Uses, in order:
#   1. cinc-auditor or inspec installed on the build machine
#   2. the official docker.io/cincproject/auditor image via podman or docker
#      (pulled on every run so it stays up to date)
#
# Env (set by the packer shell-local provisioner):
#   CIS_HOST, CIS_USER, CIS_SSH_KEY, CIS_IMAGE
# Optional:
#   CIS_PROFILE, CIS_AUDITOR_IMAGE

set -euo pipefail

CIS_PROFILE="${CIS_PROFILE:-https://github.com/dev-sec/cis-dil-benchmark/archive/refs/heads/master.tar.gz}"
CIS_AUDITOR_IMAGE="${CIS_AUDITOR_IMAGE:-docker.io/cincproject/auditor:latest}"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
logs_dir=$(mkdir -p "${script_dir}/../logs" && cd "${script_dir}/../logs" && pwd)
report_name="cis-${CIS_IMAGE}"

key_file=$(mktemp)
trap 'rm -f "${key_file}"' EXIT
chmod 600 "${key_file}"
printf '%s\n' "${CIS_SSH_KEY}" >"${key_file}"

# auditor: command to run. key_path / out_dir: paths as the auditor sees them.
if command -v cinc-auditor >/dev/null; then
  auditor=(cinc-auditor)
  key_path="${key_file}"
  out_dir="${logs_dir}"
elif command -v inspec >/dev/null; then
  auditor=(inspec --chef-license=accept-silent)
  key_path="${key_file}"
  out_dir="${logs_dir}"
elif command -v podman >/dev/null || command -v docker >/dev/null; then
  if command -v podman >/dev/null; then
    # rootless podman: container root maps to us, so files in logs/ are ours
    runtime=(podman run)
  else
    # docker runs as root, run as us so logs/ files aren't root owned
    runtime=(docker run --user "$(id -u):$(id -g)" -e HOME=/tmp)
  fi
  # :Z relabels just these two paths for SELinux, ignored where SELinux is off.
  auditor=("${runtime[@]}" --rm --pull=always --network host
    -v "${key_file}:/cis/key:ro,Z" -v "${logs_dir}:/cis/logs:Z"
    --entrypoint cinc-auditor "${CIS_AUDITOR_IMAGE}")
  key_path=/cis/key
  out_dir=/cis/logs
else
  echo "CIS scan skipped: no cinc-auditor/inspec, podman or docker on the build machine"
  exit 0
fi

echo "Running CIS benchmark against ${CIS_USER}@${CIS_HOST}, report: logs/${report_name}.html"

# inspec exit codes: 0 all passed, 100 failures, 101 skipped only. Anything else
# is an error running the scan itself.
rc=0
"${auditor[@]}" exec "${CIS_PROFILE}" \
  --target "ssh://${CIS_USER}@${CIS_HOST}" -i "${key_path}" --sudo --no-color \
  --reporter "json:${out_dir}/${report_name}.json" "html:${out_dir}/${report_name}.html" \
  >"${logs_dir}/${report_name}.log" 2>&1 || rc=$?

if [[ ${rc} -ne 0 && ${rc} -ne 100 && ${rc} -ne 101 ]]; then
  echo "CIS scan failed to run (exit ${rc}), see logs/${report_name}.log"
  exit 0
fi

if [[ ! -s "${logs_dir}/${report_name}.json" ]]; then
  echo "CIS scan produced no report (exit ${rc}), see logs/${report_name}.log"
elif command -v jq >/dev/null; then
  jq -r '[.profiles[].controls[].results[]?.status] as $s
    | "CIS summary: \($s | map(select(. == "passed")) | length) passed, \($s | map(select(. == "failed")) | length) failed, \($s | map(select(. == "skipped")) | length) skipped"' \
    "${logs_dir}/${report_name}.json"
else
  echo "CIS scan finished (exit ${rc}), install jq for a summary"
fi
