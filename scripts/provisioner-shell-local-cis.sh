#!/bin/bash

# Runs the dev-sec CIS benchmark (https://github.com/dev-sec/cis-dil-benchmark)
# against the build VM from the machine running packer, over packer's SSH
# connection. Nothing is installed in the image.
#
# Writes the full report to logs/cis-<image>.{json,html} and prints a one line
# summary. Never fails the build: this is for tracking, not gating.
#
# Requires cinc-auditor (free InSpec build) or inspec on the build machine:
#   curl -L https://omnitruck.cinc.sh/install.sh | sudo bash -s -- -P cinc-auditor
#
# Env (set by the packer shell-local provisioner):
#   CIS_HOST, CIS_USER, CIS_SSH_KEY, CIS_IMAGE

set -euo pipefail

CIS_PROFILE="${CIS_PROFILE:-https://github.com/dev-sec/cis-dil-benchmark/archive/refs/heads/master.tar.gz}"

if command -v cinc-auditor >/dev/null; then
  auditor=(cinc-auditor)
elif command -v inspec >/dev/null; then
  auditor=(inspec --chef-license=accept-silent)
else
  echo "CIS scan skipped: cinc-auditor/inspec not installed on the build machine"
  exit 0
fi

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
logs_dir="${script_dir}/../logs"
mkdir -p "${logs_dir}"
report="${logs_dir}/cis-${CIS_IMAGE}"

key_file=$(mktemp)
trap 'rm -f "${key_file}"' EXIT
chmod 600 "${key_file}"
printf '%s\n' "${CIS_SSH_KEY}" >"${key_file}"

echo "Running CIS benchmark against ${CIS_USER}@${CIS_HOST}, report: logs/cis-${CIS_IMAGE}.html"

# inspec exit codes: 0 all passed, 100 failures, 101 skipped only. Anything else
# is an error running the scan itself.
rc=0
"${auditor[@]}" exec "${CIS_PROFILE}" \
  --target "ssh://${CIS_USER}@${CIS_HOST}" -i "${key_file}" --sudo \
  --no-color --reporter "json:${report}.json" "html:${report}.html" >"${report}.log" 2>&1 || rc=$?

if [[ ${rc} -ne 0 && ${rc} -ne 100 && ${rc} -ne 101 ]]; then
  echo "CIS scan failed to run (exit ${rc}), see logs/cis-${CIS_IMAGE}.log"
  exit 0
fi

if command -v jq >/dev/null; then
  jq -r '[.profiles[].controls[].results[]?.status] as $s
    | "CIS summary: \($s | map(select(. == "passed")) | length) passed, \($s | map(select(. == "failed")) | length) failed, \($s | map(select(. == "skipped")) | length) skipped"' \
    "${report}.json"
else
  echo "CIS scan finished (exit ${rc}), install jq for a summary"
fi
